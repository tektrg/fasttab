import Foundation
import IndieHangLog
import CloudKit
import OSLog
import FastTabSync
import FastTabReader

@MainActor
final class SyncService: NSObject, ObservableObject {
    static let shared = SyncService()

    let logger = Logger(subsystem: "app.theindie.FastTab", category: "SyncService")

    let deviceID: String
    let deviceName: String
    let deviceModel: String

    var syncEngine: CKSyncEngine?
    private lazy var syncSendCoordinator = SyncSendCoordinator { [weak self] in
        await self?.performPendingChangesSend()
    }
    /// Lazy: created on first sync use, never in demo mode (`MacDemoMode`), where sync never
    /// starts. A CKContainer traps at once in a build without the iCloud entitlement.
    private lazy var container = CKContainer(identifier: SyncConstants.containerIdentifier)
    lazy var database: CKDatabase = container.privateCloudDatabase
    nonisolated private let stateFileURL: URL
    /// `~/Library/Application Support/<bundle id>`.
    let fastTabSupportDirectory: URL
    let commandJournal: SyncCommandJournal

    // In-memory cache of records to be supplied to CKSyncEngine recordProvider
    var pendingRecordsToSave: [CKRecord.ID: CKRecord] = [:]
    /// The exact record objects handed to the engine in the batch now being
    /// sent. A save ack may only clear `pendingRecordsToSave` when the pending
    /// entry is still that same object: a newer record queued mid-flight (the
    /// 3-minute device heartbeat, a tab refresh) must survive the ack, or its
    /// pending change is later dropped as "no cached content" and never sent.
    var inFlightRecords: [CKRecord.ID: CKRecord] = [:]
    /// The phone's reader highlights + comment threads (SyncService+ReaderSync.swift).
    lazy var readerSync = ReaderMirror.makeBridge(supportDirectory: fastTabSupportDirectory)
    var readerZoneCatchUpInFlight = false
    /// The FastTab List, in `ReaderZone` beside highlights (SyncService+ReaderSync.swift).
    lazy var listSync = FastTabListSyncBridge(
        ledgerURL: fastTabSupportDirectory.appendingPathComponent("fasttab_list_sync_ledger.json"),
        store: FastTabListStore.shared
    )
    var listChangeObserver: NSObjectProtocol?
    var listSendTask: Task<Void, Never>?
    /// The phone's reading activity (progress on any page read, listed or not), mirrored to
    /// disk for the reading connector. Receive only (SyncService+ReaderSync.swift).
    lazy var activityMirror = ReadingActivityMirror(fileURL: ReadingActivityMirror.fileURL(supportDirectory: fastTabSupportDirectory))
    lazy var activitySync = ReadingActivitySyncBridge(
        ledgerURL: fastTabSupportDirectory.appendingPathComponent("reading_activity_sync_ledger.json"),
        store: activityMirror
    )
    // Server-backed records retain CloudKit system fields such as change tags.
    // Domain updates must be applied to these objects instead of recreating IDs.
    var serverRecordsByID: [CKRecord.ID: CKRecord] = [:]

    /// Live-tab publish ledger, fingerprint skip and reconcile decisions (no
    /// CloudKit I/O). Every ledger change is persisted, so deletes of tabs
    /// published before a relaunch still happen.
    var liveTabPublishState: LiveTabPublishState {
        didSet {
            guard liveTabPublishState.publishedTabRecordIDs != oldValue.publishedTabRecordIDs else { return }
            Self.persistPublishedTabRecordIDs(liveTabPublishState.publishedTabRecordIDs, deviceID: deviceID)
        }
    }
    private var lastPublishedBookmarkHashes: [String: String] = [:]
    private var lastPublishedHistoryHashes: [String: String] = [:]
    var lastPublishedTabOrderHash: String = ""
    /// Holds title-only tab order changes (SyncService+TabOrder.swift).
    var tabOrderGate = TabOrderPublishGate()
    var tabOrderFlushTask: Task<Void, Never>?
    var pendingTabOrderSlots: [OrderedTabSlot]?
    var tabStatsPublishState = TabStatsPublishState()
    var faviconPublishState = FaviconPublishState()
    /// The phone's history-free fast path (SyncService+MacDirectory.swift). The ledger is persisted.
    var macDirectory = MacDirectoryPublishState() {
        didSet {
            guard macDirectory.ledger.recordNames != oldValue.ledger.recordNames else { return }
            persistOwnedRecordLedger()
        }
    }

    private var tabDebounceTask: Task<Void, Never>?
    private var syncPollTimer: DispatchSourceTimer?
    private var pendingCommandSweepTimer: Timer?
    private var isSweepingPendingCommands = false
    private var accountChangeObserver: NSObjectProtocol?
    private var lastDevicePublishAt: Date?
    private var isInitialized = false

    /// Live-tab publish coalescing. The command bar's debounced refresh and the
    /// authoritative all-browser refresh can both request a publish within
    /// milliseconds; these two fields make the newest request win exactly once
    /// per MainActor turn instead of letting two publishers interleave their
    /// record batches and undo each other's deletions.
    var pendingLiveTabs: [BrowserSearchResult]?
    /// Browsers whose read failed in `pendingLiveTabs`' snapshot; the publish
    /// must not delete their records (see `tabRecordIDsToDelete(...sparingBrowsers:...)`).
    var pendingLiveTabsUnreadableBrowsers: Set<String> = []
    var liveTabsPublishTask: Task<Void, Never>?

    /// Drives the periodic state-zone tab reconciliation.
    var tabReconcileTimer: Timer?

    /// Serializes `reconcileStateZoneTabs()` — the mirror catch-up suspends,
    /// so a timer tick arriving mid-reconcile must not start a second
    /// overlapping reconcile.
    var isReconcilingTabs = false

    /// Change-feed copy of the state zone shared by reconcile and the sync
    /// probe (`StateZoneMirror`, `SyncService+StateZoneMirror.swift`).
    lazy var stateZoneMirror = makeStateZoneMirror()

    /// Live sync probe responder state (`SyncService+ServerProbe.swift`).
    var isListeningForServerProbe = false
    var isAnsweringServerProbe = false
    var queuedServerProbeRequest: SyncServerProbe.Request?
    var lastServerProbeCatchUp: SyncServerProbe.CatchUpResult?

    /// Set by the first CloudKit push this process actually receives.
    ///
    /// Proven, never assumed. Receiving pushes depends on a provisioning profile
    /// carrying the Push Notifications capability, and when it doesn't, nothing
    /// fails loudly — the pushes simply never arrive. Relaxing the poll on the
    /// *assumption* of push would make sync four times slower on exactly the
    /// builds where push is broken.
    private var hasReceivedCloudKitPush = false

    /// Cadence of the token-independent pending-command sweep. Deliberately
    /// slow: `CKSyncEngine`'s change feed is the delivery path, and this is only
    /// the net that catches commands the feed can no longer see (lost or
    /// invalidated change token, corrupted state file, account switch).
    nonisolated private static let pendingCommandSweepInterval: TimeInterval = 10 * 60

    /// Delay before the first sweep, so `CKSyncEngine`'s own startup fetch gets
    /// a head start and the common case never pays for the recovery scan.
    nonisolated private static let pendingCommandSweepStartupDelay: TimeInterval = 5

    // MARK: - Published Sync Health

    @Published private(set) var syncHealth: SyncHealth = .unknown
    @Published private(set) var lastSuccessfulSyncAt: Date?
    @Published private(set) var lastSyncErrorMessage: String?
    /// Outstanding un-acked work, read from `CKSyncEngine.state` — the durable
    /// queue that survives relaunch — rather than from `pendingRecordsToSave`,
    /// which only holds the *content* for those changes and is memory-only.
    @Published private(set) var pendingChangeCount: Int = 0

    private static let deviceIDDefaultsKey = "FastTab.SyncDeviceID"

    override init() {
        // Resolve or create stable device identifier
        if let existing = UserDefaults.standard.string(forKey: Self.deviceIDDefaultsKey), !existing.isEmpty {
            self.deviceID = existing
        } else {
            let newID = UUID().uuidString
            UserDefaults.standard.set(newID, forKey: Self.deviceIDDefaultsKey)
            self.deviceID = newID
        }

        self.deviceName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        self.deviceModel = Self.getMacModelName()


        // Demo mode: the throwaway demo folder (`MacDemoMode`).
        let fastTabDir = MacDemoMode.supportDirectory
        try? FileManager.default.createDirectory(at: fastTabDir, withIntermediateDirectories: true)
        self.fastTabSupportDirectory = fastTabDir
        self.stateFileURL = fastTabDir.appendingPathComponent("sync_state.dat")
        self.commandJournal = SyncCommandJournal(
            fileURL: fastTabDir.appendingPathComponent("sync_command_journal.json")
        )
        self.liveTabPublishState = LiveTabPublishState(
            deviceID: deviceID,
            publishedTabRecordIDs: Self.loadPublishedTabRecordIDs(deviceID: deviceID)
        )
        self.macDirectory.ledger = Self.loadOwnedRecordLedger(supportDirectory: fastTabDir)

        super.init()

        logger.info("SyncService initialized. deviceID=\(self.deviceID, privacy: .public) name='\(self.deviceName, privacy: .public)' model='\(self.deviceModel, privacy: .public)'")
    }

    func start() {
        // Demo mode never syncs: demo tabs must not reach the owner's iPhone or iCloud.
        guard !isInitialized, !MacDemoMode.isEnabled else { return }
        isInitialized = true

        setupSyncEngine()
        observeAccountChanges()
        refreshAccountStatus()
        publishDevice()
        fetchLatestChanges()
        queueReaderChanges()
        catchUpReaderZone()
        observeLocalFastTabListChanges()
        Task { @MainActor in
            // AppState owns BrowserTabService.shared and is still initializing here.
            // Yield before resolving it to avoid recursively entering AppState.shared.
            await Task.yield()
            self.restoreExecutingCommands()
            BrowserTabService.shared.refreshAuthoritativeLiveTabsAndPublish()
        }
        startSyncPollTimer()
        startPendingCommandSweepTimer()
        startTabReconcileTimer()
        startServerProbeListener()
    }

    /// Poll cadence before any push has arrived: the poll is the *entire* sync
    /// mechanism then, so it stays tight.
    nonisolated private static let pollOnlyInterval: TimeInterval = 15.0
    /// Poll cadence once push has proven itself — a backstop for dropped pushes,
    /// not the primary path.
    nonisolated private static let pushBackedPollInterval: TimeInterval = 60.0

    nonisolated static func pollInterval(hasReceivedPush: Bool) -> TimeInterval {
        hasReceivedPush ? pushBackedPollInterval : pollOnlyInterval
    }

    /// Ticks on a background queue: the pending-change count is read there, and main gets one
    /// short hop that only starts async work (fetch, reader catch-up, queued sends).
    private func startSyncPollTimer() {
        syncPollTimer?.cancel()
        let interval = Self.pollInterval(hasReceivedPush: hasReceivedCloudKitPush)
        let engine = syncEngine
        let readerDir = ReaderMirror.directory(supportDirectory: fastTabSupportDirectory)
        let gate = ReaderQueueGate()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(1))
        timer.setEventHandler { @Sendable [weak self] in
            let pendingCount = engine?.state.pendingRecordZoneChanges.count
            // Scanning every highlight, comment and list item for unsent edits ran on main
            // each tick. Do it only when the reader files changed (agents write comments
            // from another process) or every `ReaderQueueGate.retryEvery` ticks (retries).
            let queueReader = gate.shouldQueue(signature: ReaderQueueGate.signature(of: readerDir))
            Task { @MainActor [weak self] in
                guard let self else { return }
                Breadcrumb.note("sync poll")
                let now = Date()
                if Self.shouldPublishDeviceHeartbeat(lastPublishedAt: self.lastDevicePublishAt, now: now) {
                    self.publishDevice(at: now)
                }
                self.fetchLatestChanges()
                if queueReader { self.queueReaderChanges() }
                self.catchUpReaderZone()
                if let pendingCount { self.setPendingChangeCount(pendingCount) }
                self.scheduleDirectoryWrite()
            }
        }
        timer.resume()
        syncPollTimer = timer
    }

    // MARK: - CKSyncEngine Setup

    /// Saved sync progress from another CloudKit environment/container is dropped here.
    /// The fresh engine then reports a sign-in, which runs the new-account reset below.
    private func resetSyncStateIfScopeChanged() {
        let stampURL = fastTabSupportDirectory.appendingPathComponent(CloudKitScope.stampFileName)
        let current = CloudKitScope(containerID: SyncConstants.containerIdentifier,
                                    environment: Self.currentCloudKitEnvironment())
        let stored = CloudKitScope.load(from: stampURL)
        if CloudKitScope.requiresReset(stored: stored, current: current,
                                       hasSavedState: FileManager.default.fileExists(atPath: stateFileURL.path)) {
            logger.notice("CloudKit scope changed (\(stored?.environment.rawValue ?? "unstamped", privacy: .public) -> \(current.environment.rawValue, privacy: .public)): starting sync fresh")
            try? FileManager.default.removeItem(at: stateFileURL)
            forgetReadingActivityOfPreviousAccount()
            resetPublishState()
        }
        current.save(to: stampURL)
    }

    /// macOS gives a development-signed app (development profile: a device list) iCloud's
    /// Development data whatever its entitlement says (cloudd log, 2026-12-01). Only Developer
    /// ID / App Store signing honours the entitlement.
    nonisolated static func currentCloudKitEnvironment() -> CloudKitScope.Environment {
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "provisionprofile"),
           let data = try? Data(contentsOf: url),
           let start = data.range(of: Data("<?xml".utf8)),
           let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
           let profile = try? PropertyListSerialization.propertyList(
               from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
           profile["ProvisionedDevices"] != nil {
            return .development
        }
        let task = SecTaskCreateFromSelf(nil)
        func value(_ key: String) -> CFTypeRef? {
            guard let task else { return nil }
            return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        }
        return CloudKitScope.Environment(
            entitlementValue: value("com.apple.developer.icloud-container-environment") as? String,
            developmentSigned: (value("com.apple.security.get-task-allow") as? Bool) ?? false
        )
    }

    private func setupSyncEngine() {
        resetSyncStateIfScopeChanged()
        var lastStateSerialization: CKSyncEngine.State.Serialization?
        if FileManager.default.fileExists(atPath: stateFileURL.path) {
            if let data = try? Data(contentsOf: stateFileURL) {
                lastStateSerialization = try? PropertyListDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
            }
        }

        let config = CKSyncEngine.Configuration(
            database: database,
            stateSerialization: lastStateSerialization,
            delegate: self
        )

        let engine = CKSyncEngine(config)
        self.syncEngine = engine
        restoreCompletedCommandOutbox()

        // Ensure custom zones exist
        ensureZonesExist()
    }

    private func ensureZonesExist() {
        guard let syncEngine else { return }

        let stateZone = CKRecordZone(zoneID: SyncConstants.stateZoneID)
        let commandsZone = CKRecordZone(zoneID: SyncConstants.commandsZoneID)
        let readerZone = CKRecordZone(zoneID: SyncConstants.readerZoneID)

        syncEngine.state.add(pendingDatabaseChanges: [
            .saveZone(stateZone),
            .saveZone(commandsZone),
            .saveZone(readerZone)
        ])
    }

    nonisolated private static func eventLabel(_ event: CKSyncEngine.Event) -> String {
        String(String(describing: event).prefix(while: { $0 != "(" }))
    }

    /// Saved engine progress is written here, off main, in event order (SyncEventRouting.swift).
    nonisolated static let stateWriter = SyncStateWriter()

    // MARK: - Device State

    func publishDevice() {
        publishDevice(at: Date())
    }

    private func publishDevice(at publishedAt: Date) {
        guard let syncEngine else { return }

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let device = SyncedDevice(
            id: deviceID,
            name: deviceName,
            modelName: deviceModel,
            lastSeenAt: publishedAt,
            appVersion: appVersion,
            kind: .mac,
            capabilities: SyncedDeviceCapability.currentMac,
            cloudKitEnvironment: Self.currentCloudKitEnvironment()
        )

        let recordID = CKRecord.ID(recordName: device.id, zoneID: SyncConstants.stateZoneID)
        let record = serverRecordsByID[recordID].map { device.applying(to: $0) }
            ?? device.toRecord(zoneID: SyncConstants.stateZoneID)
        pendingRecordsToSave[record.recordID] = record
        lastDevicePublishAt = publishedAt

        syncEngine.state.add(pendingRecordZoneChanges: [
            .saveRecord(record.recordID)
        ])
        logger.info("Queued device record publish for \(self.deviceName, privacy: .public)")
        sendPendingChanges()
    }

    // MARK: - Live Tabs Publishing

    func updateLiveTabs(_ tabs: [BrowserSearchResult], unreadableBrowsers: Set<String> = []) {
        noteTabsForWebSnapshot(tabs)
        tabDebounceTask?.cancel()
        tabDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000) // 1.5s debounce
            guard !Task.isCancelled, let self else { return }
            self.requestLiveTabsPublish(tabs, unreadableBrowsers: unreadableBrowsers)
        }
    }

    /// Cancels a still-pending debounced live-tab publish (the command bar's
    /// UI path). Called by the authoritative all-browser refresh so a fresher
    /// snapshot is not later overwritten by an older one re-adding a tab that
    /// has since closed.
    func cancelPendingLiveTabsPublish() {
        tabDebounceTask?.cancel()
        tabDebounceTask = nil
    }

    func publishLiveTabsNow(_ tabs: [BrowserSearchResult], unreadableBrowsers: Set<String> = []) {
        guard let syncEngine else { return }

        // Icons for the phone's tab list ride their own record, independent of
        // whether the tab records changed (an icon can resolve after its tab).
        requestFaviconsPublish(for: tabs)

        guard let plan = liveTabPublishState.planPublish(tabs, unreadableBrowsers: unreadableBrowsers) else {
            logger.info("Live tabs sync skipped (content unchanged). tabCount=\(tabs.count)")
            return
        }

        var pendingChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        for syncedTab in plan.tabsToSave {
            // Build on the server copy (keeps its change tag) so the save
            // updates rather than re-creates the record.
            let recordID = CKRecord.ID(recordName: syncedTab.id, zoneID: SyncConstants.stateZoneID)
            let record: CKRecord
            if let serverRecord = serverRecordsByID[recordID],
               serverRecord.recordType == SyncedTab.recordType {
                record = syncedTab.applying(to: serverRecord)
            } else {
                record = syncedTab.toRecord(zoneID: SyncConstants.stateZoneID)
            }
            pendingRecordsToSave[record.recordID] = record
            pendingChanges.append(.saveRecord(record.recordID))
        }
        for deleteID in plan.recordIDsToDelete {
            pendingChanges.append(.deleteRecord(deleteID))
            pendingRecordsToSave.removeValue(forKey: deleteID)
        }

        if !pendingChanges.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: pendingChanges)
            logger.info("Live tabs sync queued: \(plan.tabsToSave.count) to save, \(plan.recordIDsToDelete.count) to delete")
            sendPendingChanges()
        }
    }

    // MARK: - Bookmarks Publishing

    func updateBookmarks(_ bookmarks: [BrowserSearchResult]) {
        noteBookmarksForWebSnapshot(bookmarks)
        guard let syncEngine else { return }

        // Group bookmarks by browser and profile
        var grouped: [String: [SyncedBookmarkItem]] = [:]
        for bm in bookmarks where bm.type == .bookmark {
            let browser = bm.browserName
            // Keyed (and sent to the phone) by folder, as before display names: stable record ids,
            // and phone commands name the profile unambiguously.
            let profile = bm.profileDirectory ?? bm.profileName ?? "Default"
            let groupKey = "\(browser)|\(profile)"

            let item = SyncedBookmarkItem(
                id: bm.bookmarkID ?? bm.url,
                title: bm.title,
                url: bm.url,
                folderPath: bm.folderPath,
                dateAdded: bm.timestamp
            )
            grouped[groupKey, default: []].append(item)
        }

        var pendingChanges: [CKSyncEngine.PendingRecordZoneChange] = []

        for (groupKey, items) in grouped {
            let parts = groupKey.split(separator: "|", maxSplits: 1).map(String.init)
            let browser = parts.first ?? "Browser"
            let profile = parts.count > 1 ? parts[1] : "Default"

            let blob = SyncedBookmarkBlob(
                deviceID: deviceID,
                browserName: browser,
                profileName: profile,
                bookmarks: items
            )

            // Content-hash check to avoid redundant uploads
            if lastPublishedBookmarkHashes[blob.id] == blob.contentHash {
                continue
            }

            let recordID = CKRecord.ID(recordName: blob.id, zoneID: SyncConstants.stateZoneID)
            let record = serverRecordsByID[recordID].flatMap { blob.applying(to: $0) }
                ?? blob.toRecord(zoneID: SyncConstants.stateZoneID)
            if let record {
                lastPublishedBookmarkHashes[blob.id] = blob.contentHash
                pendingRecordsToSave[record.recordID] = record
                pendingChanges.append(.saveRecord(record.recordID))
            }
        }

        if !pendingChanges.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: pendingChanges)
            logger.info("Bookmarks sync queued: \(pendingChanges.count) blobs modified")
            sendPendingChanges()
        }
    }

    // MARK: - History Publishing

    func updateHistory(_ history: [BrowserSearchResult]) {
        guard let syncEngine else { return }

        // Group history by browser, take newest 500 per browser
        var grouped: [String: [SyncedHistoryEntry]] = [:]
        for h in history where h.type == .history {
            let browser = h.browserName
            let entry = SyncedHistoryEntry(
                title: h.title,
                url: h.url,
                lastVisitedAt: h.timestamp
            )
            grouped[browser, default: []].append(entry)
        }

        var pendingChanges: [CKSyncEngine.PendingRecordZoneChange] = []

        for (browser, entries) in grouped {
            let cappedEntries = Array(entries.prefix(500))
            let slice = SyncedHistorySlice(
                deviceID: deviceID,
                browserName: browser,
                entries: cappedEntries
            )

            // Simple hash check using entry count + newest timestamp
            let newestDate = cappedEntries.first?.lastVisitedAt.timeIntervalSince1970 ?? 0
            let historySignature = "\(cappedEntries.count)_\(newestDate)"
            if lastPublishedHistoryHashes[slice.id] == historySignature {
                continue
            }

            let recordID = CKRecord.ID(recordName: slice.id, zoneID: SyncConstants.stateZoneID)
            let record = serverRecordsByID[recordID].flatMap { slice.applying(to: $0) }
                ?? slice.toRecord(zoneID: SyncConstants.stateZoneID)
            if let record {
                lastPublishedHistoryHashes[slice.id] = historySignature
                pendingRecordsToSave[record.recordID] = record
                pendingChanges.append(.saveRecord(record.recordID))
            }
        }

        if !pendingChanges.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: pendingChanges)
            logger.info("History sync queued: \(pendingChanges.count) slices modified")
            sendPendingChanges()
        }
    }


    // MARK: - Command Response Publishing

    func pushCommandResult(_ command: SyncCommand) {
        do {
            try commandJournal.storeCompletedResponse(command)
        } catch {
            logger.error("Failed to persist command response \(command.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        guard let syncEngine else { return }

        let recordID = CKRecord.ID(recordName: command.id, zoneID: SyncConstants.commandsZoneID)
        let record: CKRecord
        if let serverRecord = serverRecordsByID[recordID],
           serverRecord.recordType == SyncCommand.recordType {
            record = command.applying(to: serverRecord)
        } else {
            record = command.toRecord(zoneID: SyncConstants.commandsZoneID)
        }
        pendingRecordsToSave[record.recordID] = record
        syncEngine.state.add(pendingRecordZoneChanges: [
            .saveRecord(record.recordID)
        ])
        logger.info("Pushed command result id=\(command.id, privacy: .public) status=\(command.status.rawValue, privacy: .public)")
        sendPendingChanges()
    }

    private func restoreCompletedCommandOutbox() {
        guard let syncEngine else { return }
        let responses = commandJournal.completedResponses
        guard !responses.isEmpty else { return }
        let records = responses.map { $0.toRecord(zoneID: SyncConstants.commandsZoneID) }
        for record in records {
            pendingRecordsToSave[record.recordID] = record
        }
        syncEngine.state.add(pendingRecordZoneChanges: records.map { .saveRecord($0.recordID) })
        logger.info("Restored \(records.count) durable command responses into CKSyncEngine")
    }

    private func restoreExecutingCommands() {
        let interruptedCommands = commandJournal.executingCommands
        guard !interruptedCommands.isEmpty else { return }

        for command in interruptedCommands {
            if let terminalResponse = Self.terminalResponseForInterruptedCommand(command) {
                pushCommandResult(terminalResponse)
            } else {
                // closeTab is intentionally re-entered through the normal
                // reconcileExecuting path; already-absent is treated as done.
                handleIncomingCommand(command)
            }
        }
        logger.info("Recovered \(interruptedCommands.count) interrupted commands from durable journal")
    }

    // MARK: - Sync Operations

    func sendPendingChanges() {
        guard syncEngine != nil else { return }
        let syncSendCoordinator = syncSendCoordinator
        Task {
            await syncSendCoordinator.requestSend()
        }
    }

    private func performPendingChangesSend() async {
        guard let syncEngine else { return }
        do {
            try await syncEngine.sendChanges()
            logger.info("Triggered CKSyncEngine sendChanges")
            applySyncSuccess()
        } catch {
            logger.error("CKSyncEngine sendChanges error: \(error.localizedDescription, privacy: .public)")
            applySyncFailure(error)
        }
    }

    /// CloudKit's silent push, forwarded by `AppDelegate`. The only event-driven
    /// trigger in the whole sync path — everything else is a timer.
    ///
    /// The menu-bar app is always running, so on the Mac this is genuinely
    /// realtime; there is no background-execution budget to negotiate with.
    func handleRemoteNotification(_ userInfo: [AnyHashable: Any]) {
        guard CloudKitPushRouting.decision(forRemoteNotification: userInfo) == .fetchChanges else {
            logger.debug("Ignoring a remote notification that is not for our CloudKit container")
            return
        }

        if !hasReceivedCloudKitPush {
            hasReceivedCloudKitPush = true
            // Restart rather than leave the tight schedule running: this is the
            // moment we learn push works, and the poll's job shrinks to a backstop.
            startSyncPollTimer()
            logger.info("First CloudKit push received; poll relaxed to \(Self.pushBackedPollInterval, privacy: .public)s")
        }

        fetchLatestChanges()
    }

    func fetchLatestChanges() {
        guard let syncEngine else { return }
        Task {
            do {
                try await syncEngine.fetchChanges()
                self.logger.info("Triggered CKSyncEngine fetchChanges")
                self.applySyncSuccess()
            } catch {
                self.logger.error("CKSyncEngine fetchChanges error: \(error.localizedDescription, privacy: .public)")
                self.applySyncFailure(error)
            }
        }
    }

    // MARK: - Sync Health

    private func observeAccountChanges() {
        guard accountChangeObserver == nil else { return }
        accountChangeObserver = NotificationCenter.default.addObserver(
            forName: .CKAccountChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAccountStatus()
            }
        }
    }

    /// Reads the iCloud account status and publishes it.
    ///
    /// This is the only place the app can learn "the user is signed out" or
    /// "iCloud is restricted on this Mac". Without it every CloudKit call just
    /// fails into `os_log` and the user sees sync silently do nothing.
    private func refreshAccountStatus() {
        Task { @MainActor in
            do {
                let accountStatus = try await self.container.accountStatus()
                let health = SyncHealthDiagnostics.health(forAccountStatus: accountStatus)
                self.syncHealth = health
                if !health.isBlocked {
                    self.lastSyncErrorMessage = nil
                }
                self.logger.info("iCloud account status: \(String(describing: accountStatus), privacy: .public) health=\(health.shortLabel, privacy: .public)")
            } catch {
                self.applySyncFailure(error)
            }
        }
    }

    /// A completed CloudKit round trip proves the account works, so this also
    /// clears any previous `.failing` — a transient network blip must never
    /// latch the UI into a permanent error state.
    /// Each assignment to a `@Published` re-renders every observing view (the menu bar
    /// included), so a poll that changes nothing assigns nothing.
    func applySyncSuccess(at completedAt: Date = Date()) {
        if syncHealth != .ok { syncHealth = .ok }
        if Self.shouldPublishSyncTime(previous: lastSuccessfulSyncAt, new: completedAt) {
            lastSuccessfulSyncAt = completedAt
        }
        if lastSyncErrorMessage != nil { lastSyncErrorMessage = nil }
        refreshPendingChangeCount()
    }

    /// "Last synced" reads "just now" under 45 s, so a fresher stamp than 30 s changes no label.
    nonisolated static let syncTimePublishGranularity: TimeInterval = 30

    nonisolated static func shouldPublishSyncTime(previous: Date?, new: Date) -> Bool {
        guard let previous else { return true }
        return new.timeIntervalSince(previous) >= syncTimePublishGranularity || new < previous
    }

    func applySyncFailure(_ error: Error) {
        let message = SyncHealthDiagnostics.userPresentableMessage(for: error)
        if syncHealth != .failing(message) { syncHealth = .failing(message) }
        if lastSyncErrorMessage != message { lastSyncErrorMessage = message }
        refreshPendingChangeCount()
    }

    private func refreshPendingChangeCount() {
        setPendingChangeCount(syncEngine?.state.pendingRecordZoneChanges.count ?? 0)
    }

    private func setPendingChangeCount(_ count: Int) {
        if pendingChangeCount != count { pendingChangeCount = count }
    }

    // MARK: - Pending Command Recovery Sweep

    private func startPendingCommandSweepTimer() {
        pendingCommandSweepTimer?.invalidate()
        pendingCommandSweepTimer = Timer.scheduledTimer(
            withTimeInterval: Self.pendingCommandSweepInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                Breadcrumb.note("command sweep")
                self?.sweepPendingCommands()
            }
        }

        let startupDelayNanoseconds = UInt64(Self.pendingCommandSweepStartupDelay * 1_000_000_000)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: startupDelayNanoseconds)
            self?.sweepPendingCommands()
        }
    }

    private func sweepPendingCommands() {
        guard syncEngine != nil, !isSweepingPendingCommands else { return }
        isSweepingPendingCommands = true
        Task { @MainActor in
            await self.scanCommandsZoneForPendingWork()
            self.isSweepingPendingCommands = false
        }
    }

    /// Re-reads the whole commands zone with a fresh change token and replays
    /// anything still pending for this Mac.
    ///
    /// Token-independent on purpose. Normal delivery rides `CKSyncEngine`'s
    /// incremental change token; if that token is ever lost or invalidated
    /// (corrupted state file, `changeTokenExpired`, account switch) the commands
    /// it would have reported are missed *permanently*, because nothing else
    /// re-discovers them.
    ///
    /// Passing `nil` for the token returns every record in the zone and needs no
    /// schema support. A `CKQuery` filtered on `status`/`targetDeviceID` would be
    /// the obvious alternative and is a trap: it requires queryable indexes this
    /// container does not define, so it fails at runtime rather than at build
    /// time.
    ///
    /// Replay is safe because `handleIncomingCommand` is idempotent — the
    /// durable `SyncCommandJournal` short-circuits anything already executing,
    /// awaiting its answering write, or answered at any point inside the
    /// command's TTL.
    private func scanCommandsZoneForPendingWork() async {
        var changeToken: CKServerChangeToken?
        var scannedRecordCount = 0
        var replayedCommandCount = 0

        while true {
            do {
                let zoneChanges = try await database.recordZoneChanges(
                    inZoneWith: SyncConstants.commandsZoneID,
                    since: changeToken
                )
                let records = zoneChanges.modificationResultsByID.values
                    .compactMap { try? $0.get().record }
                scannedRecordCount += records.count

                // Retain the server change tags: any later write to these
                // records must be an update, not a losing create.
                for record in records {
                    serverRecordsByID[record.recordID] = record
                }

                let replayableCommands = IncomingCommandFilter.redeliverableCommands(
                    in: records,
                    deviceID: deviceID
                )
                replayedCommandCount += replayableCommands.count
                for command in replayableCommands {
                    handleIncomingCommand(command)
                }

                guard zoneChanges.moreComing else { break }
                changeToken = zoneChanges.changeToken
            } catch {
                if SyncHealthDiagnostics.isExpectedMissingZone(error) {
                    logger.info("Pending-command sweep skipped: commands zone does not exist yet")
                } else {
                    logger.error("Pending-command sweep failed: \(error.localizedDescription, privacy: .public)")
                    applySyncFailure(error)
                }
                return
            }
        }

        logger.info("Pending-command sweep scanned \(scannedRecordCount) records, replayed \(replayedCommandCount) commands")
        applySyncSuccess()
    }

    /// Reacts to records CloudKit reports as gone.
    ///
    /// Three pieces of local state assume a record still exists server-side, and
    /// each one breaks differently if it is not corrected:
    /// - `serverRecordsByID` / `pendingRecordsToSave` hold a stale change tag,
    ///   so the Mac keeps trying to update a record that is not there.
    /// - the tab publish ledger drives tab *deletes*; leaving a
    ///   server-deleted ID in it makes the Mac queue a delete for an absent
    ///   record, which fails and is re-queued indefinitely.
    /// - the content fingerprints say "already published", so the content would
    ///   never be re-uploaded. Clearing them is the other half of the fix:
    ///   dropping a ledger entry alone would leave a still-open tab invisible to
    ///   the phone until its tab set happened to change.
    private func applyFetchedDeletions(_ deletions: [CKDatabase.RecordZoneChange.Deletion]) {
        guard !deletions.isEmpty else { return }

        let deletedRecordIDs = Set(deletions.map(\.recordID))
        for recordID in deletedRecordIDs {
            serverRecordsByID.removeValue(forKey: recordID)
            pendingRecordsToSave.removeValue(forKey: recordID)
        }

        liveTabPublishState.forgetServerDeletedRecords(deletedRecordIDs)
        noteDirectoryAcks(saved: [], deleted: Array(deletedRecordIDs))

        PairedPhoneStore.shared.forget(recordNames: deletions
            .filter { $0.recordType == SyncedDevice.recordType }
            .map(\.recordID.recordName))

        for deletion in deletions {
            switch deletion.recordType {
            case SyncedBookmarkBlob.recordType:
                lastPublishedBookmarkHashes.removeValue(forKey: deletion.recordID.recordName)
            case SyncedHistorySlice.recordType:
                lastPublishedHistoryHashes.removeValue(forKey: deletion.recordID.recordName)
            case SyncedTabStats.recordType:
                resetTabStatsPublishState()
            case SyncedFavicons.recordType:
                resetFaviconPublishState()
            default:
                break
            }
        }

        logger.info("Applied \(deletions.count) fetched server deletions")
    }

    // MARK: - Helpers

    nonisolated private static func getMacModelName() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }

        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let identifier = model.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { String(cString: $0) } ?? "Mac"
        }

        if identifier.contains("MacBookPro") { return "MacBook Pro" }
        if identifier.contains("MacBookAir") { return "MacBook Air" }
        if identifier.contains("MacBook") { return "MacBook" }
        if identifier.contains("Macmini") { return "Mac mini" }
        if identifier.contains("MacStudio") { return "Mac Studio" }
        if identifier.contains("MacPro") { return "Mac Pro" }
        if identifier.contains("iMac") { return "iMac" }

        return identifier.isEmpty ? "Mac" : identifier
    }

    func resetPublishState() {
        liveTabPublishState.reset()
        lastPublishedBookmarkHashes.removeAll()
        lastPublishedHistoryHashes.removeAll()
        lastPublishedTabOrderHash = ""
        tabOrderGate.reset()
        resetTabStatsPublishState()
        resetFaviconPublishState()
        pendingRecordsToSave.removeAll()
        inFlightRecords.removeAll()
        serverRecordsByID.removeAll()
        stateZoneMirror.reset()
        resetMacDirectoryState()
    }

}

// MARK: - CKSyncEngineDelegate

extension SyncService: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) {
        switch SyncEventKind(event).route {
        case .ignore:
            return
        case .persistState:
            if case .stateUpdate(let update) = event {
                Self.stateWriter.write(update.stateSerialization, to: stateFileURL)
            }
            return
        case .mainActor:
            break
        }
        Task { @MainActor in
            Breadcrumb.note("sync event \(Self.eventLabel(event))")
            switch event {
            case .accountChange(let change):
                self.logger.info("CKSyncEngine account change: \(String(describing: change.changeType), privacy: .public)")
                self.refreshAccountStatus()
                switch change.changeType {
                case .signIn, .switchAccounts:
                    if case .switchAccounts = change.changeType { self.forgetReadingActivityOfPreviousAccount() }
                    self.resetPublishState()
                    self.publishDevice()
                    self.ensureZonesExist()
                    self.resendFastTabListToNewAccount()
                case .signOut:
                    self.resetPublishState()
                @unknown default:
                    break
                }

            case .fetchedRecordZoneChanges(let fetchedChanges):
                for modification in fetchedChanges.modifications {
                    let record = modification.record
                    self.serverRecordsByID[record.recordID] = record
                    self.retainDirectoryServerRecord(record)
                    if record.recordType == SyncCommand.recordType {
                        if let command = SyncCommand(from: record) {
                            self.handleIncomingCommand(command)
                        }
                    }
                }
                PairedPhoneStore.shared.absorb(fetchedChanges.modifications.map(\.record))
                self.absorbReaderChanges(fetchedChanges.modifications.map(\.record),
                                         deletions: fetchedChanges.deletions.map(\.recordID))
                self.applyFetchedDeletions(fetchedChanges.deletions)

            case .sentRecordZoneChanges(let sentChanges):
                for saved in sentChanges.savedRecords {
                    let sent = self.inFlightRecords.removeValue(forKey: saved.recordID)
                    if Self.shouldClearPendingSave(pending: self.pendingRecordsToSave[saved.recordID], sent: sent) {
                        self.pendingRecordsToSave.removeValue(forKey: saved.recordID)
                    }
                    if saved.recordID.recordName == self.deviceID {
                        // .notice persists in the log store (info is purged within minutes).
                        self.logger.notice("Device heartbeat acknowledged by iCloud")
                    }
                    self.serverRecordsByID[saved.recordID] = saved
                    if ReaderSyncBridge.handles(saved.recordType) { self.readerSync.didSave(saved) }
                    if saved.recordType == SyncCommand.recordType {
                        do {
                            try self.commandJournal.acknowledgeCompletedResponse(
                                commandID: saved.recordID.recordName
                            )
                        } catch {
                            self.logger.error("Failed to acknowledge command response \(saved.recordID.recordName, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        }
                    }
                }
                self.listSync.didSave(sentChanges.savedRecords)
                self.listSync.didDelete(sentChanges.deletedRecordIDs)
                self.noteDirectoryAcks(saved: sentChanges.savedRecords.map(\.recordID),
                                       deleted: sentChanges.deletedRecordIDs)
                if !sentChanges.deletedRecordIDs.isEmpty {
                    // A reused record name (positional tabs) must be re-created
                    // fresh, not built on the deleted record's change tag.
                    for recordID in sentChanges.deletedRecordIDs {
                        self.serverRecordsByID.removeValue(forKey: recordID)
                        self.readerSync.didDelete(recordID)
                    }
                    self.liveTabPublishState.acknowledgeDeletions(Set(sentChanges.deletedRecordIDs))
                }
                var queuedSaveRetry = false
                for failedSave in sentChanges.failedRecordSaves {
                    self.inFlightRecords.removeValue(forKey: failedSave.record.recordID)
                    switch self.readerZoneOutcome(ofFailedSave: failedSave.record, error: failedSave.error) {
                    case .settled:
                        self.pendingRecordsToSave.removeValue(forKey: failedSave.record.recordID)
                        continue
                    case .retry(let retryRecord):
                        // Queued only; the engine sends it (a send from inside this callback
                        // trips a CloudKit assertion — seen on iOS).
                        self.pendingRecordsToSave[retryRecord.recordID] = retryRecord
                        syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(retryRecord.recordID)])
                        continue
                    case .notReader, .failed:
                        break
                    }
                    if let retryRecord = Self.recordForRetry(
                        intendedRecord: failedSave.record,
                        error: failedSave.error
                    ) {
                        self.serverRecordsByID[retryRecord.recordID] = retryRecord
                        self.pendingRecordsToSave[retryRecord.recordID] = retryRecord
                        syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(retryRecord.recordID)])
                        queuedSaveRetry = true
                        self.logger.info("Reconciled record conflict and queued retry for \(retryRecord.recordID.recordName, privacy: .public)")
                    } else {
                        self.logger.error("Failed to save record \(failedSave.record.recordID.recordName, privacy: .public): \(failedSave.error.localizedDescription, privacy: .public)")
                        // Quota and auth failures surface here rather than from
                        // sendChanges(), so this is where they become visible.
                        self.applySyncFailure(failedSave.error)
                    }
                }
                var queuedDeleteRetry = false
                for (recordID, error) in sentChanges.failedRecordDeletes {
                    if self.settleAlreadyDeletedReaderRecord(recordID, error: error) { continue }
                    syncEngine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
                    queuedDeleteRetry = true
                    self.logger.error("Failed to delete record \(recordID.recordName, privacy: .public); queued retry: \(error.localizedDescription, privacy: .public)")
                }
                let queuedRecordRetry = Self.shouldRequestRecordRetrySend(
                    queuedSaveRetry: queuedSaveRetry,
                    queuedDeleteRetry: queuedDeleteRetry
                )
                if queuedRecordRetry {
                    self.sendPendingChanges()
                }

            case .sentDatabaseChanges(let databaseChanges):
                for failedSave in databaseChanges.failedZoneSaves {
                    self.logger.error("Failed to save zone \(failedSave.zone.zoneID.zoneName, privacy: .public): \(failedSave.error.localizedDescription, privacy: .public)")
                }

            case .stateUpdate,
                 .fetchedDatabaseChanges,
                 .willFetchChanges,
                 .didFetchChanges,
                 .willFetchRecordZoneChanges,
                 .didFetchRecordZoneChanges,
                 .willSendChanges,
                 .didSendChanges:
                break

            @unknown default:
                break
            }
        }
    }

    nonisolated func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let (pendingChanges, records) = await MainActor.run {
            (syncEngine.state.pendingRecordZoneChanges, self.pendingRecordsToSave)
        }
        guard !pendingChanges.isEmpty else { return nil }

        // `pendingRecordsToSave` is memory-only while CKSyncEngine's pending
        // change list is durable, so a relaunch can leave a pending save with no
        // record behind it. Returning nil from the provider would drop it into a
        // silent void, so drop it deliberately and say so at error level.
        let batchPlan = SyncRecordBatchPlanner.plan(
            pendingChanges: pendingChanges,
            availableRecordIDs: Set(records.keys)
        )
        if !batchPlan.stalePendingSaves.isEmpty {
            await MainActor.run {
                syncEngine.state.remove(pendingRecordZoneChanges: batchPlan.stalePendingSaves)
                self.logger.error("Dropped \(batchPlan.stalePendingSaves.count) pending record saves with no cached content; the owning publisher will republish them")
                self.refreshPendingChangeCount()
            }
        }
        guard !batchPlan.deliverableChanges.isEmpty else { return nil }

        await MainActor.run {
            for case .saveRecord(let id) in batchPlan.deliverableChanges {
                self.inFlightRecords[id] = records[id]
            }
        }

        return await CKSyncEngine.RecordZoneChangeBatch(
            pendingChanges: batchPlan.deliverableChanges,
            recordProvider: { recordID in
                records[recordID]
            }
        )
    }
}
