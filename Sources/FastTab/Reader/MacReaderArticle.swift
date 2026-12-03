import CryptoKit
import FastTabSync
import Foundation
import IndieArticleCache

/// A cleaned-up article as the Mac reader shows it (Readability output). Same fields as the
/// phone's `ReaderArticle`; cached per FastTab List item so reopening is instant and offline.
struct MacReaderArticle: Codable, Equatable, Sendable {
    let title: String
    let byline: String
    let siteName: String
    /// Sanitised article HTML from Readability.
    let content: String
    let url: URL
    let extractedAt: Date

    var isEmpty: Bool { content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// The Mac reader's article cache: the shared `IndieArticleCache` (same engine as the phone's
/// reader): 30 days from the last open, size cap with least-recently-opened eviction, corrupt
/// entries dropped, so reopening is instant and works offline. Keyed by the canonical URL.
struct MacReaderArticleCache: Sendable {
    let disk: ArticleCache

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.trungluong.FastTab", isDirectory: true)
            .appendingPathComponent("ReaderArticleCache", isDirectory: true)
    }

    /// One instance per process, so every window shares one lock over the folder.
    static let shared: MacReaderArticleCache = {
        let cache = MacReaderArticleCache(directory: defaultDirectory)
        cache.migrateLegacyFiles(in: legacyDirectory)
        let disk = cache.disk
        Task.detached(priority: .utility) { disk.purgeExpired() }
        return cache
    }()

    /// Before 2026-12 the cache was one JSON file per article here, with no expiry or cap.
    private static var legacyDirectory: URL {
        defaultDirectory.deletingLastPathComponent().appendingPathComponent("ReaderCache", isDirectory: true)
    }

    init(directory: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        disk = ArticleCache(directory: directory, clock: clock)
    }

    struct Lookup: Equatable {
        let article: MacReaderArticle
        /// Older than a day: show it, then refresh quietly for the next open.
        let needsRefresh: Bool
    }

    func lookup(forURL urlString: String) -> Lookup? {
        let key = Self.key(forURL: urlString)
        guard let hit = disk.load(key: key) else { return nil }
        guard let article = try? JSONDecoder().decode(MacReaderArticle.self, from: hit.payload), !article.isEmpty else {
            disk.remove(key: key)
            return nil
        }
        return Lookup(article: article, needsRefresh: hit.needsRefresh)
    }

    func article(forURL urlString: String) -> MacReaderArticle? { lookup(forURL: urlString)?.article }

    /// Returns true when the page content differs from what was cached.
    @discardableResult
    func store(_ article: MacReaderArticle, forURL urlString: String) -> Bool {
        guard !article.isEmpty, let data = try? JSONEncoder().encode(article) else { return false }
        let result = disk.store(key: Self.key(forURL: urlString), payload: data, contentTag: Self.contentTag(article))
        if case .stored(let changed) = result { return changed }
        return false
    }

    /// A re-fetch may replace the cached copy unless it came back much smaller (paywall teaser, error page).
    static func shouldAcceptRefresh(old: MacReaderArticle, new: MacReaderArticle) -> Bool {
        !new.isEmpty && new.content.count * 2 >= old.content.count
    }

    static func key(forURL urlString: String) -> String {
        URL(string: urlString)?.readerCanonicalKey ?? urlString.lowercased()
    }

    /// Title + body, not the fetch time.
    static func contentTag(_ article: MacReaderArticle) -> String {
        SHA256.hash(data: Data((article.title + "\u{1}" + article.content).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private func migrateLegacyFiles(in legacy: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacy.path) else { return }
        for file in (try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let article = try? JSONDecoder().decode(MacReaderArticle.self, from: data), !article.isEmpty else { continue }
            store(article, forURL: article.url.absoluteString)
        }
        try? fm.removeItem(at: legacy)
    }
}

/// The reader's web resources, shared with the iPhone app (single copy in
/// `ios/FastTabMobile/Resources/`; the Mac build scripts copy them into
/// `FastTab.app/Contents/Resources/`).
enum MacReaderResources {
    static var readabilityJS: String? { load("Readability", "js") }
    static var readerTemplateHTML: String? { load("reader_template", "html") }

    private static func load(_ name: String, _ ext: String) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
