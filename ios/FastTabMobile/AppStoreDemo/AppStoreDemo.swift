#if DEBUG
import Foundation
import FastTabSync
import IndieTranscripts
import IndieMotion
import TipKit
import UIKit
import WidgetKit

/// Demo reading library (real essays, opening paragraphs only) for App Store screenshots and video. Debug builds only.
///
/// Launch with `-FastTabAppStoreDemo YES` (plus `-FastTabAppMode standalone`,
/// `-FastTabStatsDemo YES`, `-onboarding.v1.completed YES`): the FastTab List, reader
/// cache, highlights and last-opened list are filled with the articles below, and sync
/// stays off so nothing reaches iCloud. `-FastTabDemoScreen <name>` picks the opening
/// screen (`AppStoreDemo.Screen`). Driven by `marketing/appstore/tools/capture.sh`, which
/// backs up the simulator's app data first and restores it afterwards.
///
/// With `-FastTabAppMode mac` it also fills the sync cache with a demo Mac, its open browser
/// tabs and bookmarks (`seedMac`), as if FastTab for Mac had synced them.
///
/// Writes into the app's normal stores, so only run it on a simulator.
enum AppStoreDemo {
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "FastTabAppStoreDemo") }

    enum Screen: String {
        case read, reader, highlights, more, shuffle, tabs, bookmarks, transcript, listen, listenSettings, swipe, paywall
    }

    static var screen: Screen {
        UserDefaults.standard.string(forKey: "FastTabDemoScreen").flatMap(Screen.init(rawValue:)) ?? .read
    }

    struct DemoHighlight {
        let text: String
        let color: HighlightColor
        let tags: [String]
    }

    struct DemoArticle {
        let url: String
        let title: String
        let byline: String
        let siteName: String
        let excerpt: String
        let html: String
        let hoursAgo: Double
        let progress: Double
        let highlights: [DemoHighlight]
    }

    /// The article the `reader` screen opens.
    static var featured: DemoArticle { articles[0] }

    /// Real timeless essays: only each one's opening paragraphs, never the full text.
    static let articles: [DemoArticle] = [
        DemoArticle(
            url: "https://paulgraham.com/greatwork.html",
            title: "How to Do Great Work",
            byline: "Paul Graham",
            siteName: "Paul Graham",
            excerpt: "If you collected lists of techniques for doing great work in a lot of different fields, what would the intersection look like?",
            html: """
            <p>If you collected lists of techniques for doing great work in a lot of different fields, what would the intersection look like? I decided to find out by making it.</p>
            <p>Partly my goal was to create a guide that could be used by someone working in any field. But I was also curious about the shape of the intersection. And one thing this exercise shows is that it does have a definite shape; it's not just a point labelled \"work hard.\"</p>
            <p>The following recipe assumes you're very ambitious.</p>
            """,
            hoursAgo: 2, progress: 0,
            highlights: [
                DemoHighlight(text: "I decided to find out by making it.", color: HighlightColor.yellow, tags: ["work"]),
                DemoHighlight(text: "And one thing this exercise shows is that it does have a definite shape", color: HighlightColor.green, tags: ["work", "ideas"])
            ]
        ),
        DemoArticle(
            url: "https://paulgraham.com/ds.html",
            title: "Do Things that Don't Scale",
            byline: "Paul Graham",
            siteName: "Paul Graham",
            excerpt: "One of the most common types of advice we give at Y Combinator is to do things that don't scale.",
            html: """
            <p>One of the most common types of advice we give at Y Combinator is to do things that don't scale. A lot of would-be founders believe that startups either take off or don't. You build something, make it available, and if you've made a better mousetrap, people beat a path to your door as promised. Or they don't, in which case the market must not exist.</p>
            <p>Actually startups take off because the founders make them take off. There may be a handful that just grew by themselves, but usually it takes some sort of push to get them going. A good metaphor would be the cranks that car engines had before they got electric starters. Once the engine was going, it would keep going, but there was a separate and laborious process to get it going.</p>
            """,
            hoursAgo: 20, progress: 0.4,
            highlights: [
                DemoHighlight(text: "Actually startups take off because the founders make them take off.", color: HighlightColor.blue, tags: ["startups"])
            ]
        ),
        DemoArticle(
            url: "https://paulgraham.com/makersschedule.html",
            title: "Maker's Schedule, Manager's Schedule",
            byline: "Paul Graham",
            siteName: "Paul Graham",
            excerpt: "One reason programmers dislike meetings so much is that they're on a different type of schedule from other people.",
            html: """
            <p>One reason programmers dislike meetings so much is that they're on a different type of schedule from other people. Meetings cost them more.</p>
            <p>There are two types of schedule, which I'll call the manager's schedule and the maker's schedule. The manager's schedule is for bosses. It's embodied in the traditional appointment book, with each day cut into one hour intervals. You can block off several hours for a single task if you need to, but by default you change what you're doing every hour.</p>
            """,
            hoursAgo: 30, progress: 0,
            highlights: [
                DemoHighlight(text: "One reason programmers dislike meetings so much is that they're on a different type of schedule from other people.", color: HighlightColor.pink, tags: ["focus"])
            ]
        ),
        DemoArticle(
            url: "https://paulgraham.com/start.html",
            title: "How to Start a Startup",
            byline: "Paul Graham",
            siteName: "Paul Graham",
            excerpt: "You need three things to create a successful startup: good people, something customers actually want, and as little money spent as possible.",
            html: """
            <p>You need three things to create a successful startup: to start with good people, to make something customers actually want, and to spend as little money as possible. Most startups that fail do it because they fail at one of these. A startup that does all three will probably succeed.</p>
            <p>And that's kind of exciting, when you think about it, because all three are doable. Hard, but doable. And since a startup that succeeds ordinarily makes its founders rich, that implies getting rich is doable too. Hard, but doable.</p>
            <p>If there is one message I'd like to get across about startups, that's it. There is no magically difficult step that requires brilliance to solve.</p>
            """,
            hoursAgo: 52, progress: 0,
            highlights: []
        ),
        DemoArticle(
            url: "https://blog.samaltman.com/how-to-be-successful",
            title: "How To Be Successful",
            byline: "Sam Altman",
            siteName: "Sam Altman",
            excerpt: "13 thoughts about how to achieve outlier success.",
            html: """
            <p>I've observed thousands of founders and thought a lot about what it takes to make a huge amount of money or to create something important. Usually, people start off wanting the former and end up wanting the latter.</p>
            <p>Here are 13 thoughts about how to achieve such outlier success. Everything here is easier to do once you've already reached a baseline degree of success (through privilege or effort) and want to put in the work to turn that into outlier success. But much of it applies to anyone.</p>
            <p>Compounding is magic. Look for it everywhere. Exponential curves are the key to wealth generation.</p>
            """,
            hoursAgo: 75, progress: 0,
            highlights: [
                DemoHighlight(text: "Compounding is magic. Look for it everywhere.", color: HighlightColor.yellow, tags: ["ideas"])
            ]
        ),
        DemoArticle(
            url: "https://www.cs.virginia.edu/~robins/YouAndYourResearch.html",
            title: "You and Your Research",
            byline: "Richard Hamming",
            siteName: "University of Virginia",
            excerpt: "Why do so few scientists make significant contributions and so many are forgotten in the long run?",
            html: """
            <p>It's a pleasure to be here. I doubt if I can live up to the Introduction. The title of my talk is, \"You and Your Research.\" It is not about managing research, it is about how you individually do your research. I could give a talk on the other subject - but it's not, it's about you. I'm not talking about ordinary run-of-the-mill research; I'm talking about great research.</p>
            """,
            hoursAgo: 100, progress: 0,
            highlights: [
                DemoHighlight(text: "I'm not talking about ordinary run-of-the-mill research; I'm talking about great research.", color: HighlightColor.green, tags: ["work"])
            ]
        ),
        DemoArticle(
            url: "https://www.joelonsoftware.com/2000/08/09/the-joel-test-12-steps-to-better-code/",
            title: "The Joel Test: 12 Steps to Better Code",
            byline: "Joel Spolsky",
            siteName: "Joel on Software",
            excerpt: "A highly irresponsible, sloppy test to rate the quality of a software team in about 3 minutes.",
            html: """
            <p>Have you ever heard of SEMA? It's a fairly esoteric system for measuring how good a software team is. No, wait! Don't follow that link! It will take you about six years just to understand that stuff. So I've come up with my own, highly irresponsible, sloppy test to rate the quality of a software team. The great part about it is that it takes about 3 minutes. With all the time you save, you can go to medical school.</p>
            """,
            hoursAgo: 140, progress: 0,
            highlights: []
        )
    ]

    // MARK: YouTube transcript (fictional talk; the video id is not a real video)

    static let transcriptURL = URL(string: "https://www.youtube.com/watch?v=FtDemo00001")!
    static let transcriptTitle = "How I Read 50 Books a Year Without Trying"

    /// Fixed drag for the `swipe` screen: far enough right to show the MOVE TO stamp.
    static let swipeOffset = CGSize(width: 130, height: 14)

    /// The `listen` screen plays a different article than the `reader` screen.
    static var listenArticle: DemoArticle { articles[1] }

    static func transcriptArticle() -> ReaderArticle {
        let sentences = [
            "So the question I get most is how I find the time to read.",
            "And the honest answer is that I stopped trying to find time.",
            "Instead, I made reading the easiest thing to reach for.",
            "Every article I want to read goes into one list, the moment I see it.",
            "Not a dozen tabs, not a note to self, one list.",
            "Then, when I have ten minutes in a queue or on the train, I open that list.",
            "The second habit is marking the lines that matter.",
            "I highlight maybe one or two sentences per piece.",
            "Once a week I scroll through those highlights, and that is where the ideas stick.",
            "The third habit sounds strange, but I listen to a lot of my reading.",
            "Long essays become something I can finish on a walk.",
            "And videos like this one, I usually read as a transcript instead of watching.",
            "It is faster, and I can skim to the part I came for.",
            "None of this needs willpower.",
            "It just needs the next good thing to read to be one tap away.",
        ]
        var lines: [TranscriptLine] = []
        var ms = 0
        for sentence in sentences {
            lines.append(TranscriptLine(startMs: ms, durationMs: 4_500, text: sentence))
            ms += 4_500
        }
        let transcript = Transcript(videoId: "FtDemo00001", title: transcriptTitle, lang: "en",
                                    kind: .manual, availableLangs: ["en"], lines: lines)
        return TranscriptArticleBuilder.article(from: transcript, url: transcriptURL, videoID: "FtDemo00001",
                                                title: transcriptTitle, channel: "The Quiet Shelf")
    }

    /// Card thumbnail for a demo article: `demo-thumb-<index>.png`, bundled in Debug builds only
    /// (`EXCLUDED_SOURCE_FILE_NAMES` in project.yml keeps them out of Release).
    static func thumbnail(for url: URL) -> UIImage? {
        guard let index = articles.firstIndex(where: { $0.url == url.absoluteString }) else { return nil }
        return UIImage(named: "demo-thumb-\(index)")
    }

    /// Summary line for a demo article's card.
    static func excerpt(for url: URL) -> String? {
        articles.first { $0.url == url.absoluteString }?.excerpt
    }

    /// The Read tab's Emerging lane: older demo bookmarks, as the real ranking would surface them.
    static func emergingItems() -> [EmergingItem] {
        [(5, "Research", "Saved 6 weeks ago · matches work"), (4, "Ideas", "Saved 2 months ago · matches ideas"),
         (6, "Software", "Saved 3 months ago")].compactMap { index, folder, reason in
            let article = articles[index]
            guard let url = URL(string: article.url) else { return nil }
            return EmergingItem(id: "appstore-demo-emerging-\(index)", title: article.title, url: url,
                                domain: url.host() ?? "", badgeText: folder, reason: reason, lane: .forgotten)
        }
    }

    /// Clean shots: no TipKit tips, no "Search every Mac" card. Call before `Tips.configure`.
    static func hideTips() {
        Tips.hideAllTipsForTesting()
        let seen = MotionSeenState().dismissing(SearchEveryMacTipRow.tipID)
        UserDefaults.standard.set(seen.rawValue, forKey: "motionSeenState")
    }

    /// Fills the stores. Called once at launch, before the first screen appears.
    @MainActor
    static func seed() {
        let now = Date()
        let list = articles.reversed().map { article in
            SavedOnIPhoneLink(
                id: "appstore-demo-\(article.url.hashValue)",
                url: article.url,
                title: article.title,
                savedAt: now.addingTimeInterval(-article.hoursAgo * 3600)
            )
        }
        SavedOnIPhoneStore.shared.add(list)

        ReaderArticleCache.shared.save(transcriptArticle())
        for article in articles {
            guard let url = URL(string: article.url) else { continue }
            ReaderArticleCache.shared.save(ReaderArticle(
                title: article.title, byline: article.byline, siteName: article.siteName,
                content: article.html, excerpt: article.excerpt, url: url
            ))
            ReaderHighlightStore.shared.removeAll(for: url)
            for (index, highlight) in article.highlights.enumerated() {
                guard let range = serializedRange(of: highlight.text, in: article.html) else { continue }
                ReaderHighlightStore.shared.add(ReaderHighlight(
                    id: "appstore-demo-\(article.url.hashValue)-\(index)",
                    urlKey: url.readerCanonicalKey,
                    selectedText: highlight.text,
                    color: highlight.color,
                    serializedRange: range,
                    createdAt: now.addingTimeInterval(-article.hoursAgo * 3600 + Double(index) * 60),
                    title: article.title,
                    urlString: article.url,
                    tags: highlight.tags
                ))
            }
        }

        // Last Opened + the resume chip on the Read tab: part-read articles. The featured one
        // stays at 0 so the `reader` screen opens at its title.
        for article in articles where article.progress > 0 {
            guard let url = URL(string: article.url) else { continue }
            ReaderReadingProgress.shared.set(progress: article.progress, for: url)
            LastOpenedStore.shared.recordOpened(url: url, title: article.title)
            LastOpenedStore.shared.updateProgress(url: url, progress: article.progress)
        }
    }

    /// A demo Mac with open Safari/Chrome tabs and bookmarks in the sync cache.
    @MainActor
    static func seedMac() {
        let now = Date()
        let mac = SyncedDevice(id: "appstore-demo-mac", name: "MacBook Pro", modelName: "MacBook Pro",
                               lastSeenAt: now, appVersion: "1.6.0", kind: .mac)
        LocalCache.shared.updateDevice(mac)
        let browsers = ["Safari", "Safari", "Chrome", "Safari", "Chrome", "Chrome", "Safari"]
        let tabs: [(String, String, String)] = articles.enumerated().map { (browsers[$0.offset], $0.element.title, $0.element.url) }
        for (index, tab) in tabs.enumerated() {
            LocalCache.shared.updateTab(SyncedTab(
                id: "appstore-demo-tab-\(index)", deviceID: mac.id, browserName: tab.0, title: tab.1, url: tab.2,
                timestamp: now.addingTimeInterval(-Double(index) * 600),
                windowIndex: 0, tabIndex: index, tabID: index + 1
            ))
        }
        FaviconModel.shared.apply(SyncedFavicons(deviceID: mac.id, icons: demoFavicons(forURLs: tabs.map(\.2))))
        let folders = ["", "Startups", "", "Startups", "", "Research", "Software"]  // "" = Safari's bar, rest Chrome
        let bookmarks: [(String, String, String)] = articles.enumerated().map { (folders[$0.offset], $0.element.title, $0.element.url) }
        for browser in ["Safari", "Chrome"] {
            let items = bookmarks.enumerated().map { index, bookmark in
                SyncedBookmarkItem(id: "appstore-demo-\(browser)-\(index)", title: bookmark.1, url: bookmark.2,
                                   folderPath: bookmark.0.isEmpty ? "Bookmarks Bar" : "Bookmarks Bar/\(bookmark.0)",
                                   dateAdded: now.addingTimeInterval(-Double(index + 1) * 86_400))
            }
            LocalCache.shared.updateBookmarkBlob(SyncedBookmarkBlob(
                deviceID: mac.id, browserName: browser, profileName: "Default",
                bookmarks: browser == "Safari" ? items.filter { $0.folderPath == "Bookmarks Bar" } : items.filter { $0.folderPath != "Bookmarks Bar" }
            ))
        }
    }

    // MARK: Phone → demo Mac actions
    // Sync is off in demo mode, so a close/delete would only ever say "sync is off". The demo
    // Mac "does" it at once instead: the row goes from the cache and the normal success
    // wording shows (`CommandProgress.successLabel`), as a real synced Mac would end up.

    static func macResult(_ kind: SyncCommandKind) -> String { CommandProgress.successLabel(for: kind) }

    @MainActor static func closeTabOnDemoMac(id: String) { LocalCache.shared.removeTab(id: id) }

    @MainActor static func deleteBookmarkOnDemoMac(id: String) { LocalCache.shared.removeBookmark(id: id) }

    /// Site icons for the demo tabs: the real favicons, bundled as `demo-thumb-icon-<host>.png`
    /// (48 px like the Mac's synced icons, `SyncedFavicons.iconEdgePixels`; Debug only via the
    /// `demo-thumb-*` exclusion in project.yml). A host without one gets a plain letter tile.
    static func demoFavicons(forURLs urls: [String]) -> [String: Data] {
        let edge = CGFloat(SyncedFavicons.iconEdgePixels)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        var out: [(host: String, png: Data)] = []
        for url in urls {
            guard let host = SyncedFavicons.host(fromURL: url), !out.contains(where: { $0.host == host }) else { continue }
            if let png = UIImage(named: "demo-thumb-icon-\(host)")?.pngData() {
                out.append((host, png)); continue
            }
            let letter = String(host.split(separator: ".").first { $0 != "www" }?.prefix(1).uppercased() ?? "?")
            let png = UIGraphicsImageRenderer(size: CGSize(width: edge, height: edge), format: format).pngData { _ in
                UIColor.systemGray.setFill()
                UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: edge, height: edge), cornerRadius: edge * 0.22).fill()
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: edge * 0.55, weight: .semibold),
                                                            .foregroundColor: UIColor.white]
                let size = (letter as NSString).size(withAttributes: attrs)
                (letter as NSString).draw(at: CGPoint(x: (edge - size.width) / 2, y: (edge - size.height) / 2), withAttributes: attrs)
            }
            out.append((host, png))
        }
        return SyncedFavicons.select(out)
    }

    /// Home Screen widgets (Up Next, Reading Ring) on the demo library: the app's real snapshot
    /// writer stays off in demo mode, so write one snapshot from the demo articles and redraw.
    static func seedWidgets() {
        let upNext = articles.filter { $0.progress == 0 }.prefix(3).compactMap { article -> WidgetSnapshot.Link? in
            guard let url = URL(string: article.url) else { return nil }
            return WidgetSnapshot.Link(title: article.title, url: url, domain: url.host() ?? "")
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let words: [Double] = [2_250, 3_400, 3_100, 3_600, 3_050, 4_200, 3_300]  // today first; 6-day streak
        let wordsByDay = Dictionary(uniqueKeysWithValues: words.enumerated().compactMap { offset, value in
            calendar.date(byAdding: .day, value: -offset, to: today).map { ($0, value) }
        })
        let snapshot = WidgetSnapshot(upNext: Array(upNext),
                                      reading: .init(dailyWordGoal: 3_000, wordsByDay: wordsByDay),
                                      writtenAt: Date())
        try? WidgetSnapshotStore.save(snapshot)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The reader's highlight anchor (`serializeRange` in reader_template.html): the passage's
    /// UTF-16 offset in the article body's text, which for this tag-only HTML is the HTML minus tags.
    static func serializedRange(of text: String, in html: String) -> String? {
        let bodyText = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) as NSString
        let found = bodyText.range(of: text)
        guard found.location != NSNotFound else { return nil }
        let desc: [String: Any] = ["text": text, "start": found.location, "len": (text as NSString).length]
        guard let data = try? JSONSerialization.data(withJSONObject: desc) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
#endif
