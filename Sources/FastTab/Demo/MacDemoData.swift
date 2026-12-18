import Foundation

/// Made-up browsing data for marketing screenshots and screen recordings of Fast Tab for Mac.
/// Same sites and titles as the iPhone app's demo (`ios/.../AppStoreDemo/AppStoreDemo.swift`),
/// so Mac and iPhone media show one consistent library. Pure data: no disk, no browsers.
enum MacDemoData {
    struct Article: Sendable {
        let url: String
        let title: String
        let byline: String
        let siteName: String
        let html: String
        let hoursAgo: Double
        /// (text, color raw value, tags). The text must appear verbatim in `html`.
        let highlights: [(text: String, color: String, tags: [String])]
    }

    struct Tab: Sendable {
        let browser: Browser
        let title: String
        let url: String
    }

    struct Bookmark: Sendable {
        let browser: Browser
        /// "" = top of the Bookmarks Bar.
        let folder: String
        let title: String
        let url: String
    }

    enum Browser: String, CaseIterable, Sendable {
        case safari = "Safari"
        case chrome = "Google Chrome"
        case edge = "Microsoft Edge"
        case brave = "Brave Browser"

        var bundleIdentifier: String {
            switch self {
            case .safari: return "com.apple.Safari"
            case .chrome: return "com.google.Chrome"
            case .edge: return "com.microsoft.edgemac"
            case .brave: return "com.brave.Browser"
            }
        }
    }

    static let articles: [Article] = [
        Article(
            url: "https://slowpage.blog/the-art-of-the-unhurried-read",
            title: "The art of the unhurried read", byline: "Mara Ellison", siteName: "Slow Page",
            html: """
            <p>Every week we save more than we read. A link from a friend, an essay someone quoted, a long piece we promise to get to on the weekend. The pile grows quietly until saving starts to feel like a substitute for reading.</p>
            <p>The fix is not more discipline. It is a better place to read: one quiet column of text, no pop-ups, no sidebar, nothing asking for your attention except the words.</p>
            <h2>Make the page disappear</h2>
            <p>Good typography is invisible. The right line length, generous spacing and a calm background let you forget you are looking at a screen. When the page gets out of the way, ten minutes of reading feels like a small holiday.</p>
            <p>Keep only what you came for. A highlight is a note to your future self: the one sentence that made the whole article worth it.</p>
            <h2>Come back to it</h2>
            <p>Most saved articles are not forgotten, just early. A good reading list brings the right piece back at the right moment, picks up where you stopped, and keeps the lines you marked in one place.</p>
            """,
            hoursAgo: 2,
            highlights: [
                ("It is a better place to read: one quiet column of text, no pop-ups, no sidebar, nothing asking for your attention except the words.", "yellow", ["reading"]),
                ("A highlight is a note to your future self: the one sentence that made the whole article worth it.", "green", ["reading", "ideas"])
            ]
        ),
        Article(
            url: "https://fieldnotesdaily.com/how-to-take-a-real-break",
            title: "How to take a real break", byline: "Jonah Reyes", siteName: "Field Notes Daily",
            html: """
            <p>A real break is not scrolling between tasks. It is a few minutes where your attention is allowed to wander somewhere that asks nothing back.</p>
            <p>Short walks, a window, a chapter of something you chose: the best breaks are the ones you look forward to.</p>
            <h2>Small and often</h2>
            <p>Five quiet minutes every hour beat one long collapse at the end of the day.</p>
            """,
            hoursAgo: 20,
            highlights: [("Five quiet minutes every hour beat one long collapse at the end of the day.", "blue", ["health"])]
        ),
        Article(
            url: "https://studiomargin.com/a-field-guide-to-good-typography",
            title: "A field guide to good typography", byline: "Lena Fischer", siteName: "Studio Margin",
            html: """
            <p>Most reading comfort comes down to three things: how long a line is, how much space sits between lines, and how much the text stands out from the page.</p>
            <p>Aim for 60 to 75 characters a line. Shorter feels choppy, longer makes the eye lose its place.</p>
            """,
            hoursAgo: 30,
            highlights: [("Aim for 60 to 75 characters a line.", "pink", ["design"])]
        ),
        Article(
            url: "https://quietkitchen.co/one-pot-weeknight-dinners",
            title: "Ten one-pot dinners for busy weeknights", byline: "Sofia Marin", siteName: "Quiet Kitchen",
            html: """
            <p>A good weeknight dinner fits in one pot and thirty minutes. These ten recipes lean on pantry staples and finish with something fresh.</p>
            <p>Start with the lemony white bean stew: it tastes better the next day.</p>
            """,
            hoursAgo: 52,
            highlights: []
        ),
        Article(
            url: "https://northwindtravel.com/walking-lisbon-in-a-day",
            title: "Walking Lisbon in a day", byline: "Tom Hartley", siteName: "Northwind Travel",
            html: """
            <p>Lisbon rewards anyone willing to climb. This route links six viewpoints, three cafés and one very steep tram line.</p>
            <p>Start early at the castle, before the tour groups arrive, and end at sunset in Bairro Alto.</p>
            """,
            hoursAgo: 75,
            highlights: [("Start early at the castle, before the tour groups arrive, and end at sunset in Bairro Alto.", "yellow", ["travel"])]
        ),
        Article(
            url: "https://thinkingtools.dev/notes-that-compound",
            title: "Notes that compound: keeping ideas you can find again", byline: "Priya Shah", siteName: "Thinking Tools",
            html: """
            <p>The value of a note is not in writing it but in finding it again at the moment you need it.</p>
            <p>Tag lightly, link generously, and review what you saved once a week.</p>
            """,
            hoursAgo: 100,
            highlights: [("The value of a note is not in writing it but in finding it again at the moment you need it.", "green", ["ideas"])]
        ),
        Article(
            url: "https://deepsky.science/why-we-should-look-up-more",
            title: "Why we should look up more often", byline: "Ana Costa", siteName: "Deep Sky",
            html: """
            <p>On a clear night you can see a few thousand stars with your own eyes. Learning five of them is enough to never feel lost under the sky again.</p>
            """,
            hoursAgo: 140,
            highlights: []
        )
    ]

    /// Open tabs: the iPhone demo's `seedMac` tab list, in the same order.
    static let tabs: [Tab] = [
        Tab(browser: .safari, title: articles[0].title, url: articles[0].url),
        Tab(browser: .safari, title: articles[2].title, url: articles[2].url),
        Tab(browser: .safari, title: articles[4].title, url: articles[4].url),
        Tab(browser: .chrome, title: articles[5].title, url: articles[5].url),
        Tab(browser: .chrome, title: "Q4 planning board", url: "https://boards.example.com/q4-planning"),
        Tab(browser: .chrome, title: articles[3].title, url: articles[3].url),
        Tab(browser: .chrome, title: articles[6].title, url: articles[6].url),
        Tab(browser: .safari, title: articles[1].title, url: articles[1].url),
        // Mac-only extras so recordings can jump across four browsers.
        Tab(browser: .edge, title: "The quiet return of RSS", url: "https://pixelpost.news/the-quiet-return-of-rss"),
        Tab(browser: .edge, title: "Ten minutes of morning mobility", url: "https://harborfit.co/morning-mobility"),
        Tab(browser: .brave, title: "A budget that fits on one page", url: "https://ledgerlane.money/budget-in-one-page"),
        Tab(browser: .brave, title: "Planning your first overnight hike", url: "https://trailmap.camp/first-overnight-hike")
    ]

    /// Bookmarks: the iPhone demo's split (Safari = Bookmarks Bar top level, Chrome = folders).
    static let bookmarks: [Bookmark] = [
        Bookmark(browser: .safari, folder: "", title: articles[0].title, url: articles[0].url),
        Bookmark(browser: .safari, folder: "", title: articles[5].title, url: articles[5].url),
        Bookmark(browser: .safari, folder: "", title: articles[2].title, url: articles[2].url),
        Bookmark(browser: .chrome, folder: "Travel", title: articles[4].title, url: articles[4].url),
        Bookmark(browser: .chrome, folder: "Cooking", title: articles[3].title, url: articles[3].url),
        Bookmark(browser: .chrome, folder: "Health", title: articles[1].title, url: articles[1].url),
        Bookmark(browser: .chrome, folder: "Science", title: articles[6].title, url: articles[6].url)
    ]

    /// History: every demo article plus a few made-up visits, newest first.
    static func history(now: Date) -> [(browser: Browser, title: String, url: String, visitedAt: Date)] {
        var rows = articles.enumerated().map { index, article in
            (browser: index.isMultiple(of: 2) ? Browser.safari : .chrome, title: article.title, url: article.url,
             visitedAt: now.addingTimeInterval(-article.hoursAgo * 3600))
        }
        rows += [
            (.chrome, "Lemony white bean stew", "https://quietkitchen.co/lemony-white-bean-stew", now.addingTimeInterval(-55 * 3600)),
            (.safari, "Lisbon tram 28: a rider's guide", "https://northwindtravel.com/lisbon-tram-28", now.addingTimeInterval(-80 * 3600)),
            (.chrome, "Five stars every beginner should know", "https://deepsky.science/five-stars-to-know", now.addingTimeInterval(-150 * 3600)),
            (.safari, "Choosing a reading typeface", "https://studiomargin.com/choosing-a-reading-typeface", now.addingTimeInterval(-200 * 3600))
        ]
        return rows.sorted { $0.visitedAt > $1.visitedAt }
    }

    /// Made-up site icon looks (the made-up sites have no real favicons), by host in tab order;
    /// same symbols and colours as the iPhone demo's `demoFavicons`.
    static let faviconLooks: [(symbol: String, colorHex: UInt32)] = [
        ("book.closed.fill", 0xFF9500), ("textformat", 0x000000), ("map.fill", 0x30B0C7),
        ("lightbulb.fill", 0xAF52DE), ("square.grid.2x2.fill", 0x007AFF), ("fork.knife", 0xFF3B30),
        ("sparkles", 0x5856D6), ("leaf.fill", 0x34C759)
    ]

    /// Host → look index; hosts not in the tab list get one by a stable hash.
    static func faviconLookIndex(forURL urlString: String) -> Int? {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return nil }
        let hosts = tabs.compactMap { URL(string: $0.url)?.host?.lowercased() }
        var unique: [String] = []
        for h in hosts where !unique.contains(h) { unique.append(h) }
        if let index = unique.firstIndex(of: host) { return index % faviconLooks.count }
        let sum = host.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return sum % faviconLooks.count
    }

    /// Fake hosts only. Lets tests prove no real site leaks into demo output.
    static var allURLs: [String] {
        articles.map(\.url) + tabs.map(\.url) + bookmarks.map(\.url) + history(now: Date()).map(\.url)
    }
}
