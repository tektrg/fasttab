#if DEBUG
import UIKit
import WebKit

/// DEBUG-only profiling driver: with env `FASTTAB_SCROLL_SOAK=1` the reader, once its page is
/// ready, scrolls in stop-start steps (scroll ~0.3 s, rest 1.5 s) so an `xctrace` recording on a
/// real phone sees the scroll-stop and scroll-restart work without a finger on the glass.
/// Programmatic scrolling: the page's scroll/scrollend events fire as for a touch, the native
/// drag callbacks do not.
@MainActor
enum ReaderScrollSoak {
    static var isEnabled: Bool { ProcessInfo.processInfo.environment["FASTTAB_SCROLL_SOAK"] == "1" }
    private static var started = false

    /// `FASTTAB_SCROLL_SOAK_URL`: article the app opens at launch (xctrace `--launch` has no URL).
    static var launchLink: WidgetDeepLink? {
        guard let raw = ProcessInfo.processInfo.environment["FASTTAB_SCROLL_SOAK_URL"],
              let url = URL(string: raw) else { return nil }
        return .read(url: url, title: "Scroll soak", highlightID: nil)
    }

    static func startIfEnabled(_ webView: WKWebView?) {
        guard isEnabled, !started, let webView else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true   // a profiling run must not auto-lock
        // Give the recorder time to attach before the first step.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            step(webView, remaining: 24, down: true)
        }
    }

    private static func step(_ webView: WKWebView, remaining: Int, down: Bool) {
        guard remaining > 0 else { return }
        let sv = webView.scrollView
        let maxY = max(0, sv.contentSize.height - sv.bounds.height)
        var y = sv.contentOffset.y + (down ? 700 : -700)
        var nextDown = down
        if y >= maxY { y = maxY; nextDown = false }
        if y <= 0 { y = 0; nextDown = true }
        sv.setContentOffset(CGPoint(x: 0, y: y), animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            step(webView, remaining: remaining - 1, down: nextDown)
        }
    }
}
#endif
