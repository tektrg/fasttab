import AppKit
import FastTabReader
import FastTabSync
import Foundation
import IndieTestSupport
import Testing
@testable import FastTab

/// Demo-data mode (marketing screenshots): the switch, the demo browsers, and the seeded files.
/// Everything writes under a temp folder; nothing touches the real support folder or settings.
@MainActor
struct MacDemoModeTests {
    // MARK: Switch

    @Test func launchArgumentTurnsItOn() {
        #expect(MacDemoMode.isEnabled(arguments: ["FastTab", "-FastTabAppStoreDemo", "YES"], environment: [:]))
        #expect(MacDemoMode.isEnabled(arguments: ["FastTab", "-FastTabAppStoreDemo", "1"], environment: [:]))
        #expect(!MacDemoMode.isEnabled(arguments: ["FastTab", "-FastTabAppStoreDemo", "NO"], environment: [:]))
        #expect(!MacDemoMode.isEnabled(arguments: ["FastTab", "-FastTabAppStoreDemo"], environment: [:]))
        #expect(!MacDemoMode.isEnabled(arguments: ["FastTab"], environment: [:]))
    }

    @Test func environmentVariableTurnsItOn() {
        #expect(MacDemoMode.isEnabled(arguments: ["FastTab"], environment: ["FASTTAB_DEMO": "1"]))
        #expect(MacDemoMode.isEnabled(arguments: ["FastTab"], environment: ["FASTTAB_DEMO": "true"]))
        #expect(!MacDemoMode.isEnabled(arguments: ["FastTab"], environment: ["FASTTAB_DEMO": "0"]))
    }

    @Test func offByDefaultKeepsRealFolder() {
        #expect(!MacDemoMode.isEnabled)
        #expect(MacDemoMode.supportDirectory == FastTabAppIdentity.supportDirectory)
        #expect(MacDemoMode.browsingDefaults === UserDefaults.standard)
    }

    // MARK: Demo browsers

    @Test func tabsMirrorTheIPhoneDemoSplit() {
        var times: [String: Date] = [:]
        let safari = DemoBrowserBackend(browser: .safari)
            .fetchLiveTabs(fetchStart: Date(), activeTimes: &times, currentFlowSourceAppBundleIdentifier: nil)
        let chrome = DemoBrowserBackend(browser: .chrome)
            .fetchLiveTabs(fetchStart: Date(), activeTimes: &times, currentFlowSourceAppBundleIdentifier: nil)
        #expect(safari.count == 4)
        #expect(chrome.count == 4)
        #expect(safari.allSatisfy { $0.browserName == "Safari" && $0.type == .tab })
        #expect(chrome.allSatisfy { $0.browserName == "Google Chrome" && $0.type == .tab })
        #expect(safari.first?.url == "https://slowpage.blog/the-art-of-the-unhurried-read")
        #expect(chrome.contains { $0.url == "https://boards.example.com/q4-planning" })
        #expect(Set((safari + chrome).map(\.id)).count == 8)
    }

    @Test func closingADemoTabRemovesItFromTheList() {
        let closed = DemoClosedTabs()
        let safari = DemoBrowserBackend(browser: .safari, closed: closed)
        let chrome = DemoBrowserBackend(browser: .chrome, closed: closed)
        var times: [String: Date] = [:]
        let tabs = safari.fetchLiveTabs(fetchStart: Date(), activeTimes: &times, currentFlowSourceAppBundleIdentifier: nil)
        let target = tabs[1]
        #expect(safari.closeTabWithResult(target, allowPositionalFallback: true) == .closed)
        let after = safari.fetchLiveTabs(fetchStart: Date(), activeTimes: &times, currentFlowSourceAppBundleIdentifier: nil)
        #expect(after.count == tabs.count - 1)
        #expect(!after.contains { $0.url == target.url })
        #expect(safari.closeTabWithResult(target, allowPositionalFallback: true) == .notFound)
        // Another browser's tab is not this browser's to close.
        #expect(chrome.closeTabWithResult(tabs[0], allowPositionalFallback: true) == .notFound)
        #expect(chrome.fetchLiveTabs(fetchStart: Date(), activeTimes: &times, currentFlowSourceAppBundleIdentifier: nil).count == 4)
    }

    @Test func bookmarksAndHistory() {
        let safari = DemoBrowserBackend(browser: .safari)
        let chrome = DemoBrowserBackend(browser: .chrome)
        #expect(safari.fetchAllBookmarks().count == 3)
        #expect(chrome.fetchAllBookmarks().map(\.folderPath) ==
                ["Bookmarks Bar/Travel", "Bookmarks Bar/Cooking", "Bookmarks Bar/Health", "Bookmarks Bar/Science"])
        let history = safari.fetchRecentHistory(perBrowserLimit: 100) + chrome.fetchRecentHistory(perBrowserLimit: 100)
        #expect(history.count == MacDemoData.history(now: Date()).count)
        #expect(history.allSatisfy { $0.type == .history })
        #expect(chrome.searchHistory(query: "stew", limit: 10).map(\.title) == ["Lemony white bean stew"])
        #expect(safari.searchHistory(query: "stew", limit: 10).isEmpty)
        #expect(safari.fetchRecentHistory(perBrowserLimit: 2).count == 2)
    }

    @Test func faviconsAreDrawnForEveryDemoSite() throws {
        let backend = DemoBrowserBackend(browser: .safari)
        for url in MacDemoData.allURLs {
            let data = try #require(backend.fetchFaviconData(pageURL: url), "no favicon for \(url)")
            let image = try #require(NSImage(data: data))
            #expect(image.size.width > 0)
        }
        #expect(backend.fetchFaviconData(pageURL: "not a url") == nil)
    }

    @Test func onlyMadeUpSites() {
        let fakeHosts: Set<String> = ["slowpage.blog", "fieldnotesdaily.com", "studiomargin.com", "quietkitchen.co",
                                      "northwindtravel.com", "thinkingtools.dev", "deepsky.science", "boards.example.com"]
        for url in MacDemoData.allURLs {
            #expect(fakeHosts.contains(URL(string: url)?.host ?? ""), "unexpected host in \(url)")
        }
    }

    // MARK: Seeded files

    @Test func seedWritesListHighlightsAndReaderArticles() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacDemoModeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        MacDemoMode.seed(into: dir, now: Date())

        let list = FastTabListFileStore(fileURL: FastTabListStore.fileURL(in: dir), defaults: TestDefaults.make("MacDemoModeTests")).load()
        #expect(list.count == MacDemoData.articles.count)
        #expect(Set(list.map(\.url)) == Set(MacDemoData.articles.map(\.url)))

        let entries = await ReaderLibrary(directory: ReaderMirror.directory(supportDirectory: dir)).entries()
        let expected = MacDemoData.articles.flatMap { article in article.highlights.map(\.text) }
        #expect(entries.count == expected.count)
        #expect(Set(entries.map(\.highlight.selectedText)) == Set(expected))
        #expect(entries.allSatisfy { !$0.highlight.serializedRange.isEmpty && $0.highlight.title != nil })

        let cache = MacReaderArticleCache(directory: MacReaderArticleCache.directory(in: dir))
        let featured = try #require(cache.article(forURL: MacDemoData.articles[0].url))
        #expect(featured.title == "The art of the unhurried read")

        // Re-seeding replaces, never appends (each launch starts clean).
        MacDemoMode.seed(into: dir, now: Date())
        #expect(FastTabListFileStore(fileURL: FastTabListStore.fileURL(in: dir), defaults: TestDefaults.make("MacDemoModeTests")).load().count == MacDemoData.articles.count)
    }

    @Test func everyHighlightAnchorsInItsArticle() {
        for article in MacDemoData.articles {
            for highlight in article.highlights {
                #expect(MacDemoMode.serializedRange(of: highlight.text, in: article.html) != nil, "\(highlight.text)")
            }
        }
    }
}
