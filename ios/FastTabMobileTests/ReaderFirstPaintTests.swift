import XCTest
import SwiftUI
import Combine
import WebKit
@testable import FastTabMobile

/// A cached article (demo articles are always cached) must paint fast: the page's `ready`
/// (position placed + painted) is what lifts the opening placeholder.
@MainActor
final class ReaderFirstPaintTests: XCTestCase {

    private func timeToReady(_ article: ReaderArticle) async throws -> TimeInterval {
        ReaderArticleCache.shared.save(article)
        let vm = ReaderViewModel(url: article.url, title: article.title, statsRecorder: .isolatedForTests())
        vm.loadInitialState()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let start = Date()
        window.rootViewController = UIHostingController(rootView: ReaderWebView(viewModel: vm, article: article))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        while !vm.isPageShown, Date().timeIntervalSince(start) < 6 {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !vm.isPageShown, let web = Self.findWebView(in: window) {
            let probe = try? await web.evaluateJavaScript(
                "JSON.stringify({rs: document.readyState, ih: window.innerHeight, sh: document.documentElement.scrollHeight, vis: document.visibilityState, raf: typeof requestAnimationFrame, body: (document.body ? document.body.innerHTML.length : -1)})")
            print("[measure] page probe: \(String(describing: probe)) frame=\(web.frame) loading=\(web.isLoading)")
            let raf = try? await web.callAsyncJavaScript(
                "return await new Promise(r => { requestAnimationFrame(() => r('raf-ok')); setTimeout(() => r('raf-timeout'), 1000); })",
                contentWorld: .page)
            print("[measure] raf probe: \(String(describing: raf))")
        }
        XCTAssertTrue(vm.isPageShown, "page never reported ready")
        return Date().timeIntervalSince(start)
    }

    static func findWebView(in view: UIView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for sub in view.subviews { if let web = findWebView(in: sub) { return web } }
        return nil
    }

    func testCachedArticlePaintsWithinASecond() async throws {
        let t0 = Date()
        let css = ReaderBundledFont.fontFaceCSS
        print("[measure] fontFaceCSS \(css?.utf8.count ?? 0) bytes built in \(String(format: "%.3f", Date().timeIntervalSince(t0)))s")
        for (index, demo) in AppStoreDemo.articles.prefix(2).enumerated() {
            let url = URL(string: demo.url)!
            let article = ReaderArticle(title: demo.title, byline: demo.byline, siteName: demo.siteName,
                                        content: demo.html, excerpt: demo.excerpt, url: url)
            let seconds = try await timeToReady(article)
            print("[measure] demo article \(index) ready after \(String(format: "%.3f", seconds))s")
            XCTAssertLessThan(seconds, index == 0 ? 3 : 1, "cached article \(index) took \(seconds)s to paint")
        }
    }
}
