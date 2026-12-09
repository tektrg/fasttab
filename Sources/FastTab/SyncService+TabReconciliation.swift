import Foundation
import IndieHangLog
import CloudKit
import OSLog
import FastTabSync

// Split out of SyncService.swift: live-tab publish coalescing and the
// state-zone tab reconciliation both exist to keep the server's tab records
// converging to the tabs actually open in the browser.

extension SyncService {
    /// How often the state-zone reconciliation compares this device's server
    /// tab records with the open tabs. Cheap per run (the shared
    /// `StateZoneMirror` only reads what changed), but still slow on purpose:
    /// the publish path is the primary sync mechanism, and this sweep is the
    /// safety net that catches records stranded by a naming-scheme change, a
    /// reset, or a raced publish — records the publish path's delete diff can
    /// never see.
    nonisolated static let tabReconcileInterval: TimeInterval = 10 * 60

    /// Maximum age of the authoritative live-tab snapshot a reconciliation is
    /// willing to trust. Older snapshots may reflect a partial fetch, and
    /// deleting records against a partial view of the world would hide open
    /// tabs. Kept under the cache-refresh cadence so a reconcile never deletes
    /// against a snapshot that predates a tab the user just opened.
    nonisolated static let maxSnapshotAgeForReconcile: TimeInterval = 60

    /// Startup retry budget: how many 5-second waits before giving the
    /// authoritative snapshot time to hydrate. The periodic timer is the
    /// eventual backstop.
    nonisolated private static let tabReconcileStartupRetries = 6

    // MARK: - Single live-tab publisher

    /// The one entry point for live-tab sync. Both the command bar's debounced
    /// refresh and the authoritative all-browser refresh can fire within
    /// milliseconds of each other; coalescing here means the newest snapshot
    /// wins and exactly one publish runs per MainActor turn, so two publishers
    /// can never interleave their record batches and undo each other's
    /// deletions.
    func requestLiveTabsPublish(_ tabs: [BrowserSearchResult], unreadableBrowsers: Set<String> = []) {
        pendingLiveTabs = tabs
        pendingLiveTabsUnreadableBrowsers = unreadableBrowsers
        guard liveTabsPublishTask == nil else { return }
        liveTabsPublishTask = Task { @MainActor [weak self] in
            defer { self?.liveTabsPublishTask = nil }
            guard let self, let latest = self.pendingLiveTabs else { return }
            let latestUnreadableBrowsers = self.pendingLiveTabsUnreadableBrowsers
            self.pendingLiveTabs = nil
            self.pendingLiveTabsUnreadableBrowsers = []
            self.publishLiveTabsNow(latest, unreadableBrowsers: latestUnreadableBrowsers)
        }
    }

    // MARK: - State-zone reconciliation

    func startTabReconcileTimer() {
        tabReconcileTimer?.invalidate()
        tabReconcileTimer = Timer.scheduledTimer(
            withTimeInterval: Self.tabReconcileInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                Breadcrumb.note("tab reconcile")
                _ = await self?.reconcileStateZoneTabs()
            }
        }

        // First run shortly after launch, once the authoritative snapshot has
        // had a chance to hydrate. Retries a few times in case a browser fetch
        // is slow; the periodic timer above is the eventual backstop.
        Task { @MainActor [weak self] in
            for _ in 0..<Self.tabReconcileStartupRetries {
                guard let self else { return }
                if await self.reconcileStateZoneTabs() { return }
                try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
            }
        }
    }

    /// Reads every `SyncedTab` record this device has on the server (via
    /// `StateZoneMirror`) and deletes any not present in the current
    /// authoritative live-tab snapshot.
    ///
    /// The publish path only deletes what its durable ledger remembers; a
    /// record stranded by a naming-scheme change, a `resetPublishState`, or a
    /// raced publish is invisible to it and would otherwise live on the server
    /// (and show on the phone) forever. This sweep converges the server to the
    /// truth regardless of ledger state.
    ///
    /// A stale snapshot (FastTab idle, nothing refreshed it recently) triggers
    /// one authoritative refresh and a single retry, instead of deferring
    /// until the command bar happens to be opened.
    ///
    /// Returns `true` when it ran against a fresh snapshot, `false` when
    /// deferred (not hydrated yet, or still stale after the refresh).
    @discardableResult
    func reconcileStateZoneTabs() async -> Bool {
        if !isReconcilingTabs, freshAuthoritativeSnapshot() == nil {
            logger.info("Tab reconciliation: snapshot stale, refreshing live tabs first")
            await BrowserTabService.shared.refreshAuthoritativeLiveTabsAndWait()
        }
        return await reconcileAgainstFreshSnapshot()
    }

    private func reconcileAgainstFreshSnapshot() async -> Bool {
        guard !isReconcilingTabs else { return true }
        isReconcilingTabs = true
        defer { isReconcilingTabs = false }
        guard let syncEngine else { return false }
        guard freshAuthoritativeSnapshot() != nil else {
            logger.info("Tab reconciliation deferred: authoritative live-tab snapshot not fresh")
            return false
        }

        // Ledger-independent view of every record in the state zone, so a
        // record stranded outside the ledger is still found. Read from the
        // shared change-feed mirror (full walk once per launch, then only
        // what changed) instead of a nil-token walk every run; a `CKQuery`
        // would need queryable indexes this container does not define.
        do {
            try await catchUpStateZoneMirror(reason: "tab reconcile")
        } catch {
            if SyncHealthDiagnostics.isExpectedMissingZone(error) {
                logger.info("Tab reconciliation skipped: state zone does not exist yet")
            } else if error is StateZoneMirror<CKServerChangeToken>.ResetDuringCatchUp {
                logger.info("Tab reconciliation skipped: iCloud account changed mid-read")
            } else {
                logger.error("Tab reconciliation failed: \(error.localizedDescription, privacy: .public)")
                applySyncFailure(error)
            }
            return true
        }
        let allStateRecords = stateZoneMirror.records

        // Token-independent pickup of phone records: a phone that published
        // before this Mac build understood them was fetched and dropped then,
        // and CKSyncEngine's change token has moved past it.
        PairedPhoneStore.shared.absorb(allStateRecords)

        // Re-read the snapshot after the await: a publish may have refreshed
        // it during the read, and expected must reflect the newest view. The
        // rest of this function is synchronous, so no publish can interleave
        // between computing `expected` and queueing deletes.
        guard let snapshot = freshAuthoritativeSnapshot() else {
            logger.info("Tab reconciliation aborted: snapshot went stale during zone read")
            return true
        }

        let ghostTabs = MyOrderStore.shared.slots
            .filter { $0.state == .ghost }
            .map(\.asSearchResult)
        let myTabRecords = allStateRecords.filter {
            $0.recordType == SyncedTab.recordType
                && $0.recordID.recordName.hasPrefix("\(deviceID)_")
        }
        let plan = liveTabPublishState.planReconcile(
            serverTabRecords: myTabRecords.map {
                LiveTabPublishState.ServerTabRecord(recordID: $0.recordID, browserName: $0["browserName"] as? String ?? "")
            },
            snapshot: snapshot,
            ghostTabs: ghostTabs,
            // A record the publish is actively saving is a live tab, not an
            // orphan — the snapshot may simply not have caught up yet.
            isPendingSave: { self.pendingRecordsToSave[$0] != nil }
        )
        let orphanIDs = plan.orphanRecordIDs

        if !orphanIDs.isEmpty {
            for recordID in orphanIDs {
                pendingRecordsToSave.removeValue(forKey: recordID)
                serverRecordsByID.removeValue(forKey: recordID)
            }
            let orphanDeletes: [CKSyncEngine.PendingRecordZoneChange] = orphanIDs.map { .deleteRecord($0) }
            syncEngine.state.add(pendingRecordZoneChanges: orphanDeletes)
            logger.info("Tab reconciliation queued deletion of \(orphanIDs.count) orphaned tab records (server=\(plan.serverRecordCount) expected=\(plan.expectedRecordCount))")
            sendPendingChanges()
        } else {
            logger.info("Tab reconciliation: server matches live snapshot (records=\(plan.serverRecordCount))")
        }

        // Retain server change tags so any later write updates rather than
        // re-creates a record. Orphans are being deleted — their tags are moot.
        // Copies: the publish mutates these in place, and the mirror must
        // keep showing what the server holds, not unsaved local edits.
        for record in myTabRecords where !orphanIDs.contains(record.recordID) {
            serverRecordsByID[record.recordID] = record.copy() as? CKRecord
        }
        applySyncSuccess()
        return true
    }

    /// The authoritative snapshot, only when it is hydrated and recent enough
    /// to trust for deletion decisions.
    private func freshAuthoritativeSnapshot() -> AuthoritativeLiveTabSnapshot? {
        let snapshot = BrowserTabService.shared.authoritativeLiveTabSnapshot
        guard LiveTabRefreshPolicy.isSnapshotFreshForReconcile(
            isHydrated: snapshot.isHydrated,
            lastFetchedAt: snapshot.lastFetchedAt,
            now: Date(),
            maxAge: Self.maxSnapshotAgeForReconcile
        ) else {
            return nil
        }
        return snapshot
    }
}
