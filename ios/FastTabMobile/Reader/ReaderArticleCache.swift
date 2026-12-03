import Foundation
import CryptoKit
import IndieArticleCache
import UIKit

/// Persistent two-tier cache (memory + disk) for extracted `ReaderArticle`s, YouTube transcripts
/// included, so reopening a link renders instantly. The disk tier is the shared
/// `IndieArticleCache` (also used by the Mac reader): 30 days from the last open, size cap with
/// least-recently-opened eviction, corrupt entries dropped, kept in Application Support so the OS
/// does not purge it and app updates keep it.
@MainActor
public final class ReaderArticleCache: ObservableObject {
    public static let shared = ReaderArticleCache()

    /// Older than this and a reopen also refreshes the article quietly in the background.
    static let refreshAfter: TimeInterval = ArticleCache.defaultRefreshAfter

    private static let legacyIndexDefaultsKey = "FastTabMobile.readerArticleCacheIndexV1"
    private static let legacyDirectoryName = "FastTabReaderArticles"

    // Tier 1: In-memory dictionary for sub-millisecond access
    private var memoryCache: [String: ReaderArticle] = [:]

    private let disk: ArticleCache
    private var memoryWarningObserver: NSObjectProtocol?

    public init(directory: URL? = nil, maxBytes: Int = ArticleCache.defaultMaxBytes,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        let dir = directory ?? Self.defaultDirectory
        let disk = ArticleCache(directory: dir, maxBytes: maxBytes, clock: clock)
        self.disk = disk
        if directory == nil { Self.migrateLegacyCache(into: disk) }
        Task.detached(priority: .utility) { disk.purgeExpired() }

        // Evict in-memory tier under system memory pressure (disk tier remains intact)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.clearMemoryTier()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("FastTabReaderArticleCache", isDirectory: true)
    }

    // MARK: - Public API

    /// Evicts Tier 1 (RAM) cache while preserving persistent Tier 2 (disk) storage.
    public func clearMemoryTier() {
        memoryCache.removeAll()
    }

    /// Retrieves a cached article for the given URL, if available (memory, then disk).
    /// Prefer `loadArticle(for:)` on the main thread: a cached page can be megabytes.
    public func article(for url: URL) -> ReaderArticle? {
        let key = canonical(url)
        if let cached = memoryCache[key] {
            disk.touch(key: key)
            return cached
        }
        guard let hit = disk.load(key: key) else { return nil }
        guard let article = Self.decode(hit.payload) else {
            disk.remove(key: key)   // opens fine but is not an article: treat as corrupt
            return nil
        }
        memoryCache[key] = article
        return article
    }

    /// The in-memory entry only — never touches disk, safe to call while a screen is appearing.
    public func memoryArticle(for url: URL) -> ReaderArticle? {
        let key = canonical(url)
        guard let cached = memoryCache[key] else { return nil }
        let disk = disk
        Task.detached(priority: .utility) { disk.touch(key: key) }
        return cached
    }

    /// Same as `article(for:)`, but reads and decodes the disk entry off the main thread.
    public func loadArticle(for url: URL) async -> ReaderArticle? {
        if let cached = memoryArticle(for: url) { return cached }
        let key = canonical(url)
        let disk = disk
        let decoded: ReaderArticle? = await Task.detached(priority: .userInitiated) {
            guard let hit = disk.load(key: key) else { return nil }
            guard let article = Self.decode(hit.payload) else {
                disk.remove(key: key)
                return nil
            }
            return article
        }.value
        if let decoded { memoryCache[key] = decoded }
        return decoded
    }

    /// Checks whether an article is cached for the given URL (committed on disk, or in memory).
    public func hasCachedArticle(for url: URL) -> Bool {
        let key = canonical(url)
        return memoryCache[key] != nil || disk.contains(key: key)
    }

    /// The cached copy is old enough that a reopen should also re-fetch it in the background.
    public func needsRefresh(_ article: ReaderArticle, now: Date = Date()) -> Bool {
        now.timeIntervalSince(article.extractedAt) > Self.refreshAfter
    }

    /// A re-fetch may replace the cached copy unless it came back much smaller (a paywall
    /// teaser or error page standing in for the real article). Empty is already refused by `save`.
    nonisolated static func shouldAcceptRefresh(old: ReaderArticle, new: ReaderArticle) -> Bool {
        guard !new.isEmpty else { return false }
        return new.content.count * 2 >= old.content.count
    }

    /// Saves an extracted article to memory and disk. Returns true when the page content differs
    /// from what was cached (false: same page, only the fetch time moved). Empty articles are never saved.
    @discardableResult
    public func save(_ article: ReaderArticle) -> Bool {
        guard !article.isEmpty, let data = try? JSONEncoder().encode(article) else { return false }
        let key = canonical(article.url)
        memoryCache[key] = article
        let tag = Self.contentTag(article)
        if case .stored(let changed) = disk.store(key: key, payload: data, contentTag: tag) { return changed }
        return false
    }

    /// Removes a cached article for the given URL from both memory and disk.
    public func remove(for url: URL) {
        let key = canonical(url)
        memoryCache.removeValue(forKey: key)
        disk.remove(key: key)
    }

    /// Clears all cached articles from both memory and disk.
    public func clear() {
        memoryCache.removeAll()
        disk.clear()
    }

    // MARK: - Internal Helpers

    private func canonical(_ url: URL) -> String { url.readerCanonicalKey }

    private nonisolated static func decode(_ data: Data) -> ReaderArticle? {
        guard let article = try? JSONDecoder().decode(ReaderArticle.self, from: data), !article.isEmpty else { return nil }
        return article
    }

    /// What "the page changed" means: title + body, not the fetch time.
    nonisolated static func contentTag(_ article: ReaderArticle) -> String {
        SHA256.hash(data: Data((article.title + "\u{1}" + article.content).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// One-time move of the pre-2026-12 cache (Caches folder, no expiry, 50-entry cap, index in
    /// UserDefaults) into the shared cache, so nobody re-waits after the update. X posts are
    /// skipped: that old cache purged them for a caption bug and they must re-extract.
    private static func migrateLegacyCache(into disk: ArticleCache) {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let legacy = caches.appendingPathComponent(legacyDirectoryName, isDirectory: true)
        guard fm.fileExists(atPath: legacy.path) else { return }
        UserDefaults.standard.removeObject(forKey: legacyIndexDefaultsKey)
        Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file), let article = decode(data),
                      !ReaderExtractor.isTwitterURL(article.url) else { continue }
                disk.store(key: article.url.readerCanonicalKey, payload: data, contentTag: contentTag(article))
            }
            try? FileManager.default.removeItem(at: legacy)
        }
    }
}
