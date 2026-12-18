import AppKit
import Foundation

/// A browser that serves `MacDemoData` instead of reading a real browser: open tabs, bookmarks,
/// history and favicons. Used for every browser when demo mode is on (`MacDemoMode`), so no real
/// browser is ever scripted or read. Actions (activate, close, open) do nothing.
struct DemoBrowserBackend: BrowserBackend {
    let browser: MacDemoData.Browser
    let now: @Sendable () -> Date

    /// Tabs closed this run (shared by every demo browser and thread). In-memory only:
    /// each launch starts with the full demo set.
    let closed: DemoClosedTabs

    init(browser: MacDemoData.Browser, closed: DemoClosedTabs = .shared,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.browser = browser
        self.closed = closed
        self.now = now
    }

    var appName: String { browser.rawValue }
    var bundleIdentifier: String { browser.bundleIdentifier }

    func fetchLiveTabs(
        fetchStart: Date,
        activeTimes: inout [String: Date],
        currentFlowSourceAppBundleIdentifier: String?
    ) -> [BrowserSearchResult] {
        let current = now()
        let gone = closed.urls
        return MacDemoData.tabs.enumerated()
            .filter { $0.element.browser == browser && !gone.contains($0.element.url) }.enumerated().map { position, pair in
            let (index, tab) = pair
            return BrowserSearchResult(
                title: tab.title, url: tab.url, browserName: appName, type: .tab,
                timestamp: current.addingTimeInterval(-Double(index) * 600),
                windowIndex: 1, tabIndex: position + 1,
                profileName: browser == .safari ? nil : "Default",
                isCurrentFlowActiveTab: position == 0
            )
        }
    }

    func pollActiveTabKeys() -> [String] { [] }

    func fetchAllBookmarks() -> [BrowserSearchResult] {
        let current = now()
        return MacDemoData.bookmarks.enumerated().filter { $0.element.browser == browser }.map { index, bookmark in
            BrowserSearchResult(
                title: bookmark.title, url: bookmark.url, browserName: appName, type: .bookmark,
                timestamp: current.addingTimeInterval(-Double(index + 1) * 86_400),
                bookmarkID: "demo-bookmark-\(index)",
                profileName: "Default",
                folderPath: bookmark.folder.isEmpty ? "Bookmarks Bar" : "Bookmarks Bar/\(bookmark.folder)"
            )
        }
    }

    func fetchRecentHistory(perBrowserLimit: Int) -> [BrowserSearchResult] {
        Array(historyRows().prefix(max(0, perBrowserLimit)))
    }

    func searchHistory(query: String, limit: Int) -> [BrowserSearchResult] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rows = historyRows().filter {
            needle.isEmpty || $0.title.lowercased().contains(needle) || $0.url.lowercased().contains(needle)
        }
        return Array(rows.prefix(max(0, limit)))
    }

    func fetchFaviconData(pageURL: String) -> Data? {
        MacDemoFavicon.png(forURL: pageURL)
    }

    func closeTabWithResult(_ result: BrowserSearchResult, allowPositionalFallback: Bool) -> TabCloseResult {
        guard MacDemoData.tabs.contains(where: { $0.browser == browser && $0.url == result.url }),
              closed.insert(result.url) else { return .notFound }
        return .closed
    }

    /// No browser is driven; the jump is appended to `MacDemoMode.jumpLog` so a recording
    /// script can bring the matching (demo-only) browser window forward.
    func activateTab(_ result: BrowserSearchResult) {
        MacDemoMode.logJump(browser: appName, url: result.url)
    }
    func openURL(_ result: BrowserSearchResult) {}
    func deleteHistoryItem(_ result: BrowserSearchResult) {}

    private func historyRows() -> [BrowserSearchResult] {
        MacDemoData.history(now: now()).filter { $0.browser == browser }.map {
            BrowserSearchResult(title: $0.title, url: $0.url, browserName: appName, type: .history,
                                timestamp: $0.visitedAt, profileName: browser == .safari ? nil : "Default")
        }
    }
}

/// Demo tab URLs closed this run. Thread-safe: backends run on detached tasks.
final class DemoClosedTabs: @unchecked Sendable {
    static let shared = DemoClosedTabs()
    private let lock = NSLock()
    private var closed: Set<String> = []

    var urls: Set<String> { lock.withLock { closed } }

    /// True when `url` was open (not yet closed).
    func insert(_ url: String) -> Bool { lock.withLock { closed.insert(url).inserted } }
}

/// Made-up site icon: a coloured rounded square with a white SF Symbol, 64 px PNG.
enum MacDemoFavicon {
    static let edge: CGFloat = 64

    static func png(forURL urlString: String) -> Data? {
        guard let index = MacDemoData.faviconLookIndex(forURL: urlString) else { return nil }
        let look = MacDemoData.faviconLooks[index]
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(edge), pixelsHigh: Int(edge), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }

        let hex = look.colorHex
        // Fake sites' own icon colours, not app UI. indie-design: allow
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: edge, height: edge),
                     xRadius: edge * 0.22, yRadius: edge * 0.22).fill()
        let config = NSImage.SymbolConfiguration(pointSize: edge * 0.5, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        if let symbol = NSImage(systemSymbolName: look.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let size = symbol.size
            symbol.draw(in: NSRect(x: (edge - size.width) / 2, y: (edge - size.height) / 2,
                                   width: size.width, height: size.height))
        }
        context.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }
}
