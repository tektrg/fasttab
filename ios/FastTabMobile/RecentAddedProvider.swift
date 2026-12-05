import Foundation
import SwiftUI
import Combine
import OSLog
import FastTabSync

public enum RecentAddedSource: Hashable, Sendable {
    case shareSheet(commandID: String, status: String)
    case savedOnIPhone(linkID: String)
    case bookmark(
        browser: String,
        folderPath: String?,
        bookmark: SyncedBookmarkItem,
        profileName: String?,
        deviceID: String
    )

    public var badgeText: String {
        switch self {
        case .shareSheet(_, let status):
            return status.isEmpty ? "Queued to Mac" : status
        case .savedOnIPhone:
            return "FastTab List"
        case .bookmark(_, let folder, _, _, _):
            if let folder, !folder.isEmpty {
                return BookmarkTreeBuilder.splitPath(folder).last ?? folder
            }
            return "Bookmark"
        }
    }

    public var iconName: String {
        switch self {
        case .shareSheet: return "paperplane.fill"
        case .savedOnIPhone: return "iphone"
        case .bookmark: return "bookmark.fill"
        }
    }

    public var tintColor: Color {
        switch self {
        case .shareSheet: return DS.Tint.shared
        case .savedOnIPhone: return .green
        case .bookmark: return DS.Tint.bookmark
        }
    }

    /// The FastTab List item behind this row (offers "Move to Bookmarks"), if any.
    public var listItemID: String? {
        if case .savedOnIPhone(let linkID) = self { return linkID }
        return nil
    }

    /// Browser bookmarks offer "Read Later" (add to the FastTab List).
    public var isBookmark: Bool {
        if case .bookmark = self { return true }
        return false
    }
}

public struct BookmarkFolderChip: Identifiable, Hashable, Sendable {
    public var id: String { fullPath }
    public let fullPath: String
    public let displayName: String

    public init(fullPath: String, displayName: String) {
        self.fullPath = fullPath
        self.displayName = displayName
    }
}

public struct RecentAddedItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let url: URL
    public let domain: String
    public let date: Date
    public let source: RecentAddedSource
    public let folderPath: String?

    public init(
        id: String,
        title: String,
        url: URL,
        domain: String,
        date: Date,
        source: RecentAddedSource,
        folderPath: String? = nil
    ) {
        self.id = id
        self.title = title.isEmpty ? domain : title
        self.url = url
        self.domain = domain
        self.date = date
        self.source = source
        self.folderPath = folderPath
    }
}

@MainActor
public final class RecentAddedProvider: ObservableObject {
    public static let shared = RecentAddedProvider()

    @Published public private(set) var items: [RecentAddedItem] = []
    @Published public private(set) var availableFolders: [BookmarkFolderChip] = []

    private let logger = Logger(subsystem: "app.theindie.FastTab", category: "RecentAddedProvider")
    private var stateCancellable: AnyCancellable?
    private var savedOnIPhoneCancellable: AnyCancellable?

    private init() {
        drainPendingShares()
        SavedOnIPhoneStore.shared.drainPendingSaves()
        refresh()

        // Re-seed automatically whenever LocalCache updates from background sync or foreground polling
        stateCancellable = LocalCache.shared.$state
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refresh()
            }

        // Re-seed when a share-sheet save lands in the local-only list
        savedOnIPhoneCancellable = SavedOnIPhoneStore.shared.$items
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refresh()
            }
    }

    /// Drains any pending share sheet files left in the AppGroup directory by `ShareViewController`.
    /// The folder scan and file reads run off main; the commands are recorded back on main.
    /// Drains are chained so two calls never ingest (and delete) the same file twice.
    @discardableResult
    public func drainPendingShares() -> Task<Void, Never> {
        let previous = drainTask
        let task = Task { [weak self] in
            await previous?.value
            let commands = await Task.detached(priority: .userInitiated) { Self.takePendingShareCommands() }.value
            for command in commands {
                LocalCache.shared.recordSentCommand(command)
                self?.logger.info("Ingested pending share command: \(command.id, privacy: .public)")
            }
        }
        drainTask = task
        return task
    }

    private var drainTask: Task<Void, Never>?

    nonisolated private static func takePendingShareCommands() -> [SyncCommand] {
        let pendingDir = AppGroupContainer.directoryURL.appendingPathComponent("pending_shares", isDirectory: true)
        guard FileManager.default.fileExists(atPath: pendingDir.path) else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: pendingDir, includingPropertiesForKeys: nil)) ?? []
        var commands: [SyncCommand] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let command = try? JSONDecoder().decode(SyncCommand.self, from: data) {
                commands.append(command)
            }
            try? FileManager.default.removeItem(at: file)
        }
        return commands
    }

    private var bookmarksTask: Task<Void, Never>?

    /// Rebuilds the combined list of recent bookmarks and desk queue / share sheet additions.
    /// Share-sheet items are gathered here; the synced bookmarks (can be thousands) are walked
    /// off the main thread, so a refresh on foreground doesn't freeze the open screen.
    public func refresh() {
        drainPendingShares()
        SavedOnIPhoneStore.shared.drainPendingSaves()

        let state = LocalCache.shared.state
        var gathered: [RecentAddedItem] = []
        var seenNormalizedURLs = Set<String>()

        // 1. Ingest Share Sheet / Desk Queue items (.openOnMac commands)
        for command in state.sentCommands where command.kind == .openOnMac {
            guard let data = command.payloadJSON.data(using: .utf8),
                  let payload = try? JSONDecoder().decode(OpenOnMacPayload.self, from: data),
                  let url = URL(string: payload.url),
                  url.scheme?.hasPrefix("http") == true else {
                continue
            }

            let normalized = Self.normalize(url)
            if !seenNormalizedURLs.contains(normalized) {
                seenNormalizedURLs.insert(normalized)
                let delivery = LocalCache.shared.delivery(forCommandID: command.id)
                let progress = CommandProgress.of(command: command, delivery: delivery)

                gathered.append(RecentAddedItem(
                    id: "share_\(command.id)",
                    title: payload.title ?? url.host() ?? payload.url,
                    url: url,
                    domain: url.host() ?? "",
                    date: command.issuedAt,
                    source: .shareSheet(commandID: command.id, status: progress.label),
                    folderPath: nil
                ))
            }
        }

        // 2. Ingest local-only saves from the share sheet ("Save to iPhone").
        // Mac-bound commands above win the dedupe so a link sent both ways
        // keeps its delivery status row.
        for link in SavedOnIPhoneStore.shared.items {
            guard let url = URL(string: link.url),
                  url.scheme?.hasPrefix("http") == true else {
                continue
            }

            let normalized = Self.normalize(url)
            if !seenNormalizedURLs.contains(normalized) {
                seenNormalizedURLs.insert(normalized)
                gathered.append(RecentAddedItem(
                    id: "saved_\(link.id)",
                    title: (link.title?.isEmpty == false) ? link.title! : (url.host() ?? link.url),
                    url: url,
                    domain: url.host() ?? "",
                    date: link.savedAt,
                    source: .savedOnIPhone(linkID: link.id),
                    folderPath: nil
                ))
            }
        }

        // 3. Ingest Synced Bookmarks (off the main thread)
        bookmarksTask?.cancel()
        let blobs = state.bookmarkBlobs
        bookmarksTask = Task.detached(priority: .userInitiated) { [weak self] in
            let (bookmarks, folders) = Self.gatherBookmarks(blobs, skipping: seenNormalizedURLs)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.availableFolders = folders
                // Sort newest first
                self.items = (gathered + bookmarks).sorted { $0.date > $1.date }
            }
        }
    }

    private nonisolated static func gatherBookmarks(
        _ blobs: [SyncedBookmarkBlob], skipping alreadySeen: Set<String>
    ) -> ([RecentAddedItem], [BookmarkFolderChip]) {
        var gathered: [RecentAddedItem] = []
        var seenNormalizedURLs = alreadySeen
        var folderMap: [String: String] = [:] // fullPath -> displayName
        for blob in blobs {
            for bm in blob.bookmarks {
                guard let url = URL(string: bm.url), url.scheme?.hasPrefix("http") == true else { continue }
                if let folder = bm.folderPath, !folder.isEmpty {
                    let leafName = BookmarkTreeBuilder.splitPath(folder).last ?? folder
                    folderMap[folder] = leafName
                }

                let normalized = Self.normalize(url)
                if !seenNormalizedURLs.contains(normalized) {
                    seenNormalizedURLs.insert(normalized)
                    gathered.append(RecentAddedItem(
                        id: "bm_\(blob.id)_\(bm.id)",
                        title: bm.title.isEmpty ? (url.host() ?? bm.url) : bm.title,
                        url: url,
                        domain: url.host() ?? "",
                        date: bm.dateAdded ?? blob.updatedAt,
                        source: .bookmark(
                            browser: blob.browserName,
                            folderPath: bm.folderPath,
                            bookmark: bm,
                            profileName: blob.profileName,
                            deviceID: blob.deviceID
                        ),
                        folderPath: bm.folderPath
                    ))
                }
            }
        }

        // Sort folder chips by display name
        let folders = folderMap.map { BookmarkFolderChip(fullPath: $0.key, displayName: $0.value) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        return (gathered, folders)
    }

    public func removeItem(id: String) {
        items.removeAll { $0.id == id }
    }

    /// Deletes one row the way its source allows (queued Mac delete for a bookmark, cancel for a
    /// queued share, Trash for a phone-saved link) and returns the toast text. Shared by the
    /// Read tab's shelf and the "View all" screen.
    @discardableResult
    public func delete(_ item: RecentAddedItem) -> String {
        let message: String
        switch item.source {
        case .bookmark(let browser, _, let bookmark, let profileName, let deviceID):
            SyncConsumer.shared.sendDeleteBookmark(
                bookmark: bookmark,
                browserName: browser,
                profileName: profileName,
                targetDeviceID: deviceID
            )
            LocalCache.shared.removeBookmark(id: bookmark.id)
            message = "Queued delete — confirm on your Mac"
        case .shareSheet(let commandID, _):
            SyncConsumer.shared.cancelQueuedCommand(id: commandID)
            LocalCache.shared.removeSentCommand(id: commandID)
            message = "Removed link"
        case .savedOnIPhone(let linkID):
            SavedOnIPhoneStore.shared.remove(id: linkID)
            message = "Moved to Trash"
        }
        withAnimation { removeItem(id: item.id) }
        return message
    }

    public func items(filteredByFolder folderPath: String?) -> [RecentAddedItem] {
        guard let folderPath, !folderPath.isEmpty else {
            return items
        }
        return items.filter { item in
            guard let itemFolder = item.folderPath else { return false }
            return itemFolder == folderPath || itemFolder.hasPrefix(folderPath + "/") || itemFolder.contains("/" + folderPath + "/") || itemFolder.hasSuffix("/" + folderPath)
        }
    }

    private nonisolated static func normalize(_ url: URL) -> String {
        let host = (url.host() ?? "").lowercased()
        let path = url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let query = (url.query() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            return "\(host)/\(path)".lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else {
            return "\(host)/\(path)?\(query)".lowercased()
        }
    }
}
