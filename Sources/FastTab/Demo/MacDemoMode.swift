import FastTabReader
import FastTabSync
import Foundation

/// Demo-data mode for marketing screenshots and screen recordings: every surface shows
/// `MacDemoData` instead of the owner's real browsers, bookmarks, history, highlights and
/// FastTab List. Works in Debug and release-signed builds.
///
/// Switch (either one, read once at launch):
///   `open dist/FastTab.app --args -FastTabAppStoreDemo YES`   (same argument as the iPhone app)
///   `FASTTAB_DEMO=1 dist/FastTab.app/Contents/MacOS/FastTab`
///
/// When on:
/// - every browser is a `DemoBrowserBackend` (no browser is scripted or read, Finder included);
/// - app files live in a throwaway folder under the temp directory (`supportDirectory`), wiped
///   and re-seeded each launch with the demo FastTab List, highlights and reader articles;
/// - tab order, recency and frecency use a throwaway settings domain, never the real one;
/// - iCloud sync never starts, so nothing reaches the owner's iPhone or the server.
enum MacDemoMode {
    static let launchArgument = "-FastTabAppStoreDemo"
    static let environmentKey = "FASTTAB_DEMO"
    static let defaultsSuiteName = "app.theindie.FastTab.demo"

    /// Read once per process: the mode never changes while the app runs.
    static let isEnabled: Bool = isEnabled(arguments: CommandLine.arguments,
                                           environment: ProcessInfo.processInfo.environment)

    /// Pure switch, for tests. `-FastTabAppStoreDemo YES|1|true` or `FASTTAB_DEMO=1|YES|true`.
    static func isEnabled(arguments: [String], environment: [String: String]) -> Bool {
        if let value = environment[environmentKey], isTruthy(value) { return true }
        guard let index = arguments.firstIndex(of: launchArgument) else { return false }
        let next = arguments.index(after: index)
        return next < arguments.endIndex && isTruthy(arguments[next])
    }

    private static func isTruthy(_ value: String) -> Bool {
        ["1", "yes", "true"].contains(value.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// The app's data folder: the throwaway demo folder in demo mode, else
    /// `~/Library/Application Support/<bundle id>`. Every Mac store resolves its files from here.
    static var supportDirectory: URL {
        isEnabled ? demoSupportDirectory : FastTabAppIdentity.supportDirectory
    }

    static let demoSupportDirectory: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("FastTabDemo", isDirectory: true)
        .appendingPathComponent(FastTabAppIdentity.bundleIdentifier, isDirectory: true)

    /// Settings for stores that hold browsing data (tab order, recency): a throwaway domain in
    /// demo mode, cleared at `prepare()`.
    static var browsingDefaults: UserDefaults {
        isEnabled ? (UserDefaults(suiteName: defaultsSuiteName) ?? .standard) : .standard
    }

    /// One line per tab the bar opened in demo mode: `<browser>\t<url>`. Recording scripts
    /// watch it to switch the real (demo-profile) browser window. Wiped with the demo folder.
    static var jumpLog: URL { demoSupportDirectory.appendingPathComponent("jumps.tsv") }

    static func logJump(browser: String, url: String, to file: URL = jumpLog) {
        let line = Data("\(browser)\t\(url)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? line.write(to: file)
        }
    }

    // MARK: - Seeding

    /// Wipes and re-seeds the demo folder and settings. Call once at launch, before any store
    /// loads. No-op when demo mode is off.
    @MainActor
    static func prepare() {
        guard isEnabled else { return }
        UserDefaults(suiteName: defaultsSuiteName)?.removePersistentDomain(forName: defaultsSuiteName)
        seed(into: demoSupportDirectory, now: Date())
    }

    /// Fresh demo files in `directory`: FastTab List, reader highlights, reader article cache.
    @MainActor
    static func seed(into directory: URL, now: Date) {
        let fm = FileManager.default
        try? fm.removeItem(at: directory)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        // FastTab List: every article, newest saved first (same as the iPhone demo).
        let list = MacDemoData.articles.map { article in
            SavedOnIPhoneLink(id: "demo-list-\(stableID(article.url))", url: article.url, title: article.title,
                              savedAt: now.addingTimeInterval(-article.hoursAgo * 3600))
        }
        try? FastTabListFileStore(fileURL: FastTabListStore.fileURL(in: directory),
                                  defaults: UserDefaults(suiteName: defaultsSuiteName) ?? .standard).write(list)

        // Highlights (Settings > Highlights reads the reader mirror).
        let mirror = ReaderMirror(directory: ReaderMirror.directory(supportDirectory: directory))
        mirror.performBatch {
            for highlight in highlightRecords(now: now) { _ = mirror.applyRemote(highlight) }
        }

        // Reader articles, so opening a demo page in the Mac reader works offline.
        let cache = MacReaderArticleCache(directory: MacReaderArticleCache.directory(in: directory))
        for article in MacDemoData.articles {
            guard let url = URL(string: article.url) else { continue }
            _ = cache.store(MacReaderArticle(title: article.title, byline: article.byline, siteName: article.siteName,
                                             content: article.html, url: url,
                                             extractedAt: now.addingTimeInterval(-article.hoursAgo * 3600)),
                            forURL: article.url)
        }
    }

    /// The phone's highlight payload shape (`ReaderHighlightInfo` decodes it).
    private struct HighlightPayload: Encodable {
        let id: String
        let urlKey: String
        let selectedText: String
        let color: String
        let serializedRange: String
        let createdAt: Date
        let title: String
        let urlString: String
        let tags: [String]
    }

    static func highlightRecords(now: Date) -> [SyncedReaderHighlight] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var out: [SyncedReaderHighlight] = []
        for article in MacDemoData.articles {
            guard let url = URL(string: article.url) else { continue }
            for (index, highlight) in article.highlights.enumerated() {
                let id = "demo-hl-\(stableID(article.url))-\(index)"
                let payload = HighlightPayload(
                    id: id, urlKey: url.readerCanonicalKey, selectedText: highlight.text, color: highlight.color,
                    serializedRange: serializedRange(of: highlight.text, in: article.html) ?? "",
                    createdAt: now.addingTimeInterval(-article.hoursAgo * 3600 + Double(index) * 60),
                    title: article.title, urlString: article.url, tags: highlight.tags)
                guard let data = try? encoder.encode(payload) else { continue }
                out.append(SyncedReaderHighlight(id: id, urlKey: url.readerCanonicalKey, payload: data))
            }
        }
        return out
    }

    /// Same anchor as the iPhone demo: the passage's UTF-16 offset in the tag-stripped HTML.
    static func serializedRange(of text: String, in html: String) -> String? {
        let bodyText = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) as NSString
        let found = bodyText.range(of: text)
        guard found.location != NSNotFound else { return nil }
        let desc: [String: Any] = ["text": text, "start": found.location, "len": (text as NSString).length]
        guard let data = try? JSONSerialization.data(withJSONObject: desc, options: .sortedKeys) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Deterministic across launches (unlike `hashValue`).
    private static func stableID(_ s: String) -> String {
        String(s.unicodeScalars.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1.value) }, radix: 36)
    }
}
