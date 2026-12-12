import Foundation
import SwiftUI
import FastTabSync

/// The **FastTab List** (read-later list; type keeps its older "Saved on iPhone"
/// name). Rules live in `FastTabListLibrary`, disk format in `FastTabListFileStore`;
/// this class publishes them to SwiftUI and debounces writes.
///
/// `items` is live items only, so the Read feed, Shuffle, widgets and search never
/// see Trash; `trashedItems` feeds `FastTabListTrashView`.
///
/// The share extension cannot reach this store, so new saves land as one JSON file
/// each in the app-group `pending_saves` directory and are drained on launch and
/// foreground (which also purges Trash older than 30 days).
///
/// Synced across devices by `FastTabListSyncBridge` (owned by `SyncConsumer`): local
/// changes post `fastTabListDidChangeLocally`; remote ones arrive through
/// `FastTabListSyncStore` and post nothing (no echo).
@MainActor
public final class SavedOnIPhoneStore: ObservableObject {
    public static let shared = SavedOnIPhoneStore()

    @Published public private(set) var items: [SavedOnIPhoneLink] = []
    @Published public private(set) var trashedItems: [SavedOnIPhoneLink] = []
    /// Live items by `URL.readerCanonicalKey`, rebuilt with `items`: cheap per-row lookups
    /// (Read Again membership, read count) for links that came from anywhere.
    private var liveByCanonicalKey: [String: SavedOnIPhoneLink] = [:]

    private var library: FastTabListLibrary
    private let fileStore: FastTabListFileStore
    private let pendingSavesContainerURL: URL?
    private let now: () -> Date
    private let writeDebounce: Duration
    private var pendingWriteTask: Task<Void, Never>?

    init(
        fileStore: FastTabListFileStore = FastTabListFileStore(),
        pendingSavesContainerURL: URL? = AppGroupContainer.directoryURL,
        now: @escaping () -> Date = Date.init,
        writeDebounce: Duration = .milliseconds(500)
    ) {
        self.fileStore = fileStore
        self.pendingSavesContainerURL = pendingSavesContainerURL
        self.now = now
        self.writeDebounce = writeDebounce
        self.library = FastTabListLibrary(items: fileStore.load())
        publish()
        drainPendingSaves()
    }

    public func item(forURL url: String) -> SavedOnIPhoneLink? {
        library.item(forURL: url)
    }

    /// Ingests share-extension saves and purges expired Trash. Idempotent:
    /// pending files are deleted as they are read.
    public func drainPendingSaves() {
        let drained = pendingSavesContainerURL.map { SavedOnIPhoneFiles.drain(containerURL: $0) } ?? []
        mutate { library in
            library.purgeExpiredTrash(now: self.now())
            drained.forEach { library.save($0, now: self.now()) }
        }
    }

    /// Saves links added inside the app (clipboard, onboarding) the same way as
    /// share saves: same URL is one item, and a trashed one is restored.
    public func add(_ links: [SavedOnIPhoneLink]) {
        guard !links.isEmpty else { return }
        mutate { library in links.forEach { library.save($0, now: self.now()) } }
    }

    /// "Read Later" on a bookmark: false when the link isn't a web page.
    @discardableResult
    public func readLater(url: String, title: String?) -> Bool {
        guard let link = FastTabListBridge.readLaterLink(url: url, title: title, now: now()) else { return false }
        add([link])
        return true
    }

    /// The live (not trashed) list item for this link, matched by canonical URL.
    public func liveItem(for url: URL) -> SavedOnIPhoneLink? {
        liveByCanonicalKey[url.readerCanonicalKey]
    }

    /// In **Read Again**: a live list item with the flag. Trashed items are not.
    public func isReadAgain(_ url: URL) -> Bool {
        liveItem(for: url)?.isReadAgain == true
    }

    /// Live items marked Read Again (Shuffle and Emerging draw from these).
    public var readAgainItems: [SavedOnIPhoneLink] {
        items.filter(\.isReadAgain)
    }

    /// "Read Again" on any link: marks the list item, adding one first (the way Read Later
    /// does) when the link isn't in the list. `localReadCount` seeds the item's read count.
    /// False when the link isn't a web page.
    @discardableResult
    public func markReadAgain(url: String, title: String?, localReadCount: Int = 0) -> Bool {
        guard var link = FastTabListBridge.readLaterLink(url: url, title: title, now: now()) else { return false }
        link.readCount = localReadCount
        mutate { $0.markReadAgain(link, now: self.now()) }
        return true
    }

    /// "Remove from Read Again". The item stays in the list.
    public func removeFromReadAgain(url: URL) {
        guard let item = liveItem(for: url) else { return }
        mutate { $0.setReadAgain(id: item.id, false, now: self.now()) }
    }

    /// A reread finished in the reader (`ReadSession`); ignored for links not in the list.
    /// `announce: false` (the open reader): see `recordProgress(url:progress:announce:)`.
    public func recordFinishedRead(url: URL, announce: Bool = true) {
        mutate(announce: announce) { $0.recordFinishedRead(url: url.absoluteString, now: self.now()) }
    }

    /// Delete from the list = move to Trash.
    public func remove(id: String) { mutate { $0.moveToTrash(id: id, now: self.now()) } }
    public func restore(id: String) { mutate { $0.restore(id: id, now: self.now()) } }
    public func deleteNow(id: String) { mutate { $0.deleteNow(id: id, now: self.now()) } }
    public func emptyTrash() { mutate { $0.emptyTrash(now: self.now()) } }
    public func setRead(id: String, _ isRead: Bool) { mutate { $0.setRead(id: id, isRead, now: self.now()) } }

    /// Called by the reader; ignored for articles that aren't in the list. `announce: false`
    /// (the open reader): saved and synced, but `items` (and every list watching it) is only
    /// refreshed by `announcePendingChanges()`, so screens under the reader don't re-render mid-scroll.
    public func recordProgress(url: URL, progress: Double, announce: Bool = true) {
        var updated = library
        guard updated.recordProgress(url: url.absoluteString, progress: progress, now: now()) else { return }
        library = updated
        if announce { publish() } else { hasUnannouncedChanges = true }
        scheduleWrite()
        NotificationCenter.default.post(name: .fastTabListDidChangeLocally, object: nil)
    }

    /// Writes any debounced change now (app going to background).
    public func flushPendingWrite() {
        guard pendingWriteTask != nil else { return }
        pendingWriteTask?.cancel()
        pendingWriteTask = nil
        writeNow()
    }

    private func mutate(announce: Bool = true, _ change: (inout FastTabListLibrary) -> Void) {
        let before = library
        change(&library)
        guard library != before else { return }
        if announce { publish() } else { hasUnannouncedChanges = true }
        scheduleWrite()
        NotificationCenter.default.post(name: .fastTabListDidChangeLocally, object: nil)
    }

    /// Remote changes: published and written, but not announced as local edits.
    private func applySynced(_ change: (inout FastTabListLibrary) -> Void) {
        change(&library)
        publish()
        scheduleWrite()
    }

    public func announcePendingChanges() {
        guard hasUnannouncedChanges else { return }
        publish()
    }
    private var hasUnannouncedChanges = false

    private func publish() {
        hasUnannouncedChanges = false
        let live = library.liveItems
        let trashed = library.trashedItems
        if live != items {
            var byKey: [String: SavedOnIPhoneLink] = [:]
            for item in live {
                guard let url = URL(string: item.url) else { continue }
                byKey[url.readerCanonicalKey] = item
            }
            liveByCanonicalKey = byKey
            items = live
        }
        if trashed != trashedItems { trashedItems = trashed }
    }

    private func scheduleWrite() {
        pendingWriteTask?.cancel()
        let delay = writeDebounce
        pendingWriteTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.pendingWriteTask = nil
            self.writeNow()
        }
    }

    private func writeNow() {
        try? fileStore.write(Array(library.itemsByID.values))
    }
}

extension Notification.Name {
    /// The user changed the FastTab List on this device (SyncConsumer sends it, debounced).
    static let fastTabListDidChangeLocally = Notification.Name("FastTabMobile.fastTabListDidChangeLocally")
}

extension SavedOnIPhoneStore: FastTabListSyncStore {
    public func listItemsForSync() -> [SavedOnIPhoneLink] {
        Array(library.itemsByID.values)
    }

    public func applyRemoteListItem(_ item: SavedOnIPhoneLink) -> SavedOnIPhoneLink {
        if let current = library.itemsByID[item.id], FastTabListMerge.merge(current, item) == current { return current }
        var merged = item
        applySynced { merged = $0.applyRemote(item) }
        return merged
    }

    public func removeRemoteListItem(id: String) {
        guard library.itemsByID[id] != nil else { return }
        applySynced { $0.removeRemote(id: id, now: self.now()) }
    }
}
