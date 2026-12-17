import XCTest
import WebKit
@testable import FastTabMobile

/// A cached article (demo articles are always cached) must paint fast: the page's `ready`
/// (position placed + painted) is what lifts the reader's opening placeholder.
/// Drives the real template in a real, on-screen WKWebView.
@MainActor
final class ReaderFirstPaintTests: XCTestCase {

    private final class ReadySpy: NSObject, WKScriptMessageHandler {
        var readyAt: Date?
        var domAt: Date?
        var notes: [String] = []
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "ready", readyAt == nil { readyAt = Date() }
            if message.name == "probeDOM", domAt == nil { domAt = Date() }
            if message.name == "probeDOM" || message.name == "probeError" { notes.append("\(message.name): \(message.body)") }
        }
    }

    private func timeToReady(_ article: ReaderArticle) async throws -> (dom: TimeInterval?, ready: TimeInterval?) {
        let spy = ReadySpy()
        let config = WKWebViewConfiguration()
        for name in JSMessage.allCases.map(\.rawValue) + ["probeDOM", "probeError"] {
            config.userContentController.add(spy, name: name)
        }
        config.userContentController.addUserScript(WKUserScript(
            source: """
            window.addEventListener('error', function(e){ window.webkit.messageHandlers.probeError.postMessage(String(e.message) + ' @' + e.lineno); });
            var __ftStartEpoch = Date.now();
            document.addEventListener('DOMContentLoaded', function(){
              var t = performance.timing;
              window.webkit.messageHandlers.probeDOM.postMessage(JSON.stringify({
                scriptStartEpoch: __ftStartEpoch, navStart: t.navigationStart, responseEnd: t.responseEnd,
                domLoading: t.domLoading, domInteractive: t.domInteractive, dclEpoch: Date.now() }));
            });
            """,
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let web = WKWebView(frame: host.view.bounds, configuration: config)
        host.view.addSubview(web)
        defer {
            window.isHidden = true
            JSMessage.allCases.forEach { config.userContentController.removeScriptMessageHandler(forName: $0.rawValue) }
            config.userContentController.removeScriptMessageHandler(forName: "probeDOM"); config.userContentController.removeScriptMessageHandler(forName: "probeError")
        }
        let vm = ReaderViewModel(url: article.url, title: article.title, statsRecorder: .isolatedForTests())
        let start = Date()
        print("[measure] swift start epoch \(Int(start.timeIntervalSince1970 * 1000))")
        ReaderWebView.loadTemplate(into: web, viewModel: vm, article: article)
        print("[measure] loadTemplate (Swift, main) \(String(format: "%.3f", Date().timeIntervalSince(start)))s")
        while spy.readyAt == nil, Date().timeIntervalSince(start) < 8 {
            try await Task.sleep(for: .milliseconds(10))
        }
        spy.notes.forEach { print("[measure] page note: \($0)") }
        if spy.readyAt == nil {
            let probe = try? await web.evaluateJavaScript(
                "JSON.stringify({rs: document.readyState, ih: window.innerHeight, vis: document.visibilityState, body: (document.body ? document.body.innerHTML.length : -1)})")
            print("[measure] page probe: \(String(describing: probe)) loading=\(web.isLoading)")
        }
        return (spy.domAt.map { $0.timeIntervalSince(start) }, spy.readyAt.map { $0.timeIntervalSince(start) })
    }

    func testCachedArticlePaintsWithinASecond() async throws {
        for (index, demo) in AppStoreDemo.articles.prefix(3).enumerated() {
            let article = ReaderArticle(title: demo.title, byline: demo.byline, siteName: demo.siteName,
                                        content: demo.html, excerpt: demo.excerpt, url: URL(string: demo.url)!)
            let t = try await timeToReady(article)
            print("[measure] demo article \(index): DOMContentLoaded \(t.dom.map { String(format: "%.3f", $0) } ?? "never")s, ready \(t.ready.map { String(format: "%.3f", $0) } ?? "never")s")
            // The first view pays the web-content process launch; later ones must be quick.
            XCTAssertNotNil(t.ready, "page \(index) never reported ready")
            if let ready = t.ready {
                XCTAssertLessThan(ready, index == 0 ? 3 : 1, "cached article \(index) took \(ready)s to paint")
            }
        }
    }
}
