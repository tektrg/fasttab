import Foundation
import OSLog

/// Which cards the Shuffle decks (Read's and Highlights') have swiped past today.
///
/// Deliberately resets every calendar day and is never synced to the Mac: a
/// skip only means "not interested right now," not "remove this bookmark," so
/// it has no business travelling further than this phone.
private struct RandomFeedSkipRecord: Codable {
    var day: String
    var skippedIDs: Set<String>
}

@MainActor
public final class RandomFeedSkipStore: ObservableObject {
    public static let shared = RandomFeedSkipStore()

    @Published private var skippedIDs: Set<String> = []

    private let logger = Logger(subsystem: "app.theindie.FastTab", category: "RandomFeedSkipStore")
    private let fileURL: URL

    private static let fileName = "random_feed_skips.json"

    public init(customFileURL: URL? = nil) {
        self.fileURL = customFileURL ?? AppGroupContainer.fileURL(forFileNamed: Self.fileName)
        let url = fileURL
        loadTask = Task { [weak self] in
            let record = await Task.detached(priority: .userInitiated) { Self.readDisk(url) }.value
            self?.finishLoading(record)
        }
    }

    // Read off main (UI-never-waits). A skip made before the file lands is kept: the two sets merge.
    private var loadTask: Task<Void, Never>?
    private var isLoaded = false
    private var saveAfterLoad = false

    /// Waits for the file (tests).
    func waitUntilLoaded() async { await loadTask?.value }

    public func isSkipped(_ id: String) -> Bool {
        skippedIDs.contains(id)
    }

    public func skip(_ id: String) {
        skippedIDs.insert(id)
        saveToDisk()
    }

    public func resetToday() {
        // Also drops what the file still holds when the reset beats the load.
        loadedSkipsCleared = true
        if !isLoaded { saveAfterLoad = true }
        guard !skippedIDs.isEmpty else { return }
        skippedIDs.removeAll()
        saveToDisk()
    }

    private var loadedSkipsCleared = false

    nonisolated private static func readDisk(_ url: URL) -> RandomFeedSkipRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RandomFeedSkipRecord.self, from: data)
    }

    private func finishLoading(_ record: RandomFeedSkipRecord?) {
        isLoaded = true
        if let record, record.day == Self.todayKey(), !loadedSkipsCleared {
            let merged = skippedIDs.union(record.skippedIDs)
            if merged != skippedIDs { skippedIDs = merged }
        }
        if saveAfterLoad { saveAfterLoad = false; saveToDisk() }
    }

    private func saveToDisk() {
        guard isLoaded else { saveAfterLoad = true; return }
        let record = RandomFeedSkipRecord(day: Self.todayKey(), skippedIDs: skippedIDs)
        do {
            let dir = fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(record)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to save random feed skip store: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func todayKey() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return formatter.string(from: Date())
    }
}

/// Links and bookmark folders the user told Shuffle never to surface again
/// ("Don't surface" in the card's long-press menu). Unlike `RandomFeedSkipStore`
/// this never expires; like it, it stays on this phone.
@MainActor
public final class RandomFeedHiddenStore: ObservableObject {
    public static let shared = RandomFeedHiddenStore()

    private struct Record: Codable {
        var urls: Set<String> = []
        /// `"<browser>|<profile>|<folder path>"`; hiding a folder hides its subfolders too.
        var folders: Set<String> = []
    }

    @Published private var record = Record()

    private let logger = Logger(subsystem: "app.theindie.FastTab", category: "RandomFeedHiddenStore")
    private let fileURL: URL

    public init(customFileURL: URL? = nil) {
        self.fileURL = customFileURL ?? AppGroupContainer.fileURL(forFileNamed: "random_feed_hidden.json")
        let url = fileURL
        loadTask = Task { [weak self] in
            let decoded = await Task.detached(priority: .userInitiated) { () -> Record? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(Record.self, from: data)
            }.value
            self?.finishLoading(decoded)
        }
    }

    // Read off main (UI-never-waits). Hides made before the file lands are kept: the sets merge.
    private var loadTask: Task<Void, Never>?
    private var isLoaded = false
    private var saveAfterLoad = false

    /// Waits for the file (tests).
    func waitUntilLoaded() async { await loadTask?.value }

    private func finishLoading(_ decoded: Record?) {
        isLoaded = true
        if let decoded {
            let merged = Record(urls: record.urls.union(decoded.urls), folders: record.folders.union(decoded.folders))
            if merged.urls != record.urls || merged.folders != record.folders { record = merged }
        }
        if saveAfterLoad { saveAfterLoad = false; save() }
    }

    nonisolated public static func folderKey(browserName: String, profileName: String, folderPath: String) -> String {
        "\(browserName)|\(profileName)|\(BookmarkTreeBuilder.splitPath(folderPath).joined(separator: "/"))"
    }

    public func isHidden(url: URL) -> Bool {
        record.urls.contains(Self.urlKey(url))
    }

    public func isHidden(folderKey: String) -> Bool {
        record.folders.contains { folderKey == $0 || folderKey.hasPrefix($0 + "/") }
    }

    public func hide(url: URL) {
        record.urls.insert(Self.urlKey(url))
        save()
    }

    public func hide(folderKey: String) {
        record.folders.insert(folderKey)
        save()
    }

    private static func urlKey(_ url: URL) -> String {
        var s = url.absoluteString.lowercased()
        if s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private func save() {
        guard isLoaded else { saveAfterLoad = true; return }
        do {
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(record).write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to save random feed hidden store: \(error.localizedDescription, privacy: .public)")
        }
    }
}
