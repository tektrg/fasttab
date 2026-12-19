import XCTest
import WebKit
@testable import FastTabMobile

/// A cached article (demo articles are always cached) must paint fast: the page's `ready`
/// (position placed + painted) lifts the reader's opening placeholder. Drives the real template
/// in real, on-screen WKWebViews. Measured 2026-12-17 on the Air simulator: the page itself
/// parses in <0.3 s; the seconds were WebKit starting a web-content process for each new view.
@MainActor
final class ReaderFirstPaintTests: XCTestCase {

    private final class Spy: NSObject, WKScriptMessageHandler {
        var readyAt: Date?
        var navStart: Double?
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "ready", readyAt == nil { readyAt = Date() }
            if message.name == "probeNav", let ms = message.body as? Double { navStart = ms }
        }
    }

    private var window: UIWindow!
    private var host: UIViewController!

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        host = nil
    }

    private func demoArticles() -> [ReaderArticle] {
        AppStoreDemo.articles.prefix(4).map { demo in
            ReaderArticle(title: demo.title, byline: demo.byline, siteName: demo.siteName,
                          content: demo.html, excerpt: demo.excerpt, url: URL(string: demo.url)!)
        }
    }

    /// Loads `article` into `web` and waits for the page's `ready`. Returns (wait before the
    /// page started, total) in seconds, nil total if it never reported.
    private func open(_ article: ReaderArticle, in web: WKWebView, spy: Spy) async throws -> (boot: Double?, total: Double?) {
        spy.readyAt = nil
        spy.navStart = nil
        let vm = ReaderViewModel(url: article.url, title: article.title, statsRecorder: .isolatedForTests())
        let start = Date()
        ReaderWebView.loadTemplate(into: web, viewModel: vm, article: article)
        while spy.readyAt == nil, Date().timeIntervalSince(start) < 8 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let boot = spy.navStart.map { $0 / 1000 - start.timeIntervalSince1970 }
        return (boot, spy.readyAt.map { $0.timeIntervalSince(start) })
    }

    private func makeWebView(spy: Spy, configuration: WKWebViewConfiguration = WKWebViewConfiguration()) -> WKWebView {
        for name in JSMessage.allCases.map(\.rawValue) + ["probeNav"] {
            configuration.userContentController.add(spy, name: name)
        }
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.webkit.messageHandlers.probeNav.postMessage(performance.timing.navigationStart);",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: host.view.bounds, configuration: configuration)
        host.view.addSubview(web)
        return web
    }

    private func fmt(_ t: (boot: Double?, total: Double?)) -> String {
        "boot \(t.boot.map { String(format: "%.3f", $0) } ?? "?")s total \(t.total.map { String(format: "%.3f", $0) } ?? "never")s"
    }

    /// What the reader does: a warm web view made after launch (`ReaderWebViewPool.warmUpAfterLaunch`, the app's path) is
    /// handed to the first open, so even the first cached article paints within a second.
    func testA_CachedArticlesPaintWithinASecondFromTheWarmPool() async throws {
        let pool = ReaderWebViewPool(makeConfiguration: { WKWebViewConfiguration() })
        pool.warmUpAfterLaunch()
        // Idle on the first screen: settle 1.5 s + WebKit load + its process boot (~2.5 s on the Air simulator).
        // An article opened sooner paints without the head start (owner chose this, 2026-12-19).
        try await Task.sleep(for: .seconds(6))
        for (index, article) in demoArticles().enumerated() {
            let spy = Spy()
            let web = pool.take()
            for name in JSMessage.allCases.map(\.rawValue) + ["probeNav"] {
                web.configuration.userContentController.removeScriptMessageHandler(forName: name)
                web.configuration.userContentController.add(spy, name: name)
            }
            web.frame = host.view.bounds
            host.view.addSubview(web)
            let t = try await open(article, in: web, spy: spy)
            print("[measure] pooled view, article \(index): \(fmt(t))")
            web.removeFromSuperview()
            XCTAssertNotNil(t.total, "article \(index) never painted")
            if let total = t.total { XCTAssertLessThan(total, 1.0, "article \(index) took \(total)s") }
            try await Task.sleep(for: .seconds(4))   // reading time; the pool refills 1 s after an open, then boots ~2.5 s
        }
    }

    /// The old way, for comparison: a brand-new web view per open (measurement, printed only).
    func testB_FreshViewsAfterwardsMeasurement() async throws {
        for (index, article) in demoArticles().enumerated() {
            let spy = Spy()
            let web = makeWebView(spy: spy)
            let t = try await open(article, in: web, spy: spy)
            print("[measure] cold fresh view, article \(index): \(fmt(t))")
            web.removeFromSuperview()
        }
    }
}
