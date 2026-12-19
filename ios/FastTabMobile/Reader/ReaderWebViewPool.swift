import UIKit
import WebKit

/// Keeps one reader web view ready, so opening an article never waits for WebKit to start.
///
/// Measured on the Air simulator (2026-12-17, `ReaderFirstPaintTests`): a cached article's page
/// parses in under 0.3 s, but a brand-new WKWebView waited 4.1 s (first open after launch), then
/// 2.3 s, then 0.9 s before its page even started: WebKit launching a web-content process for
/// it. The reader showed its placeholder all that time. The pool starts that process after launch
/// (`warmUpAfterLaunch`, once the first screen has settled) and hands the warm view to the next reader; a new one is
/// warmed right after, while the person reads.
///
/// Transcript pages need a different configuration (autoplaying embedded player) and still get
/// a fresh view. A taken view is never returned: its page and handlers belong to that reader.
@MainActor
final class ReaderWebViewPool {
    static let shared = ReaderWebViewPool(makeConfiguration: ReaderWebViewPool.articleConfiguration)

    /// The configuration every article reader uses (transcripts add autoplay on top).
    static func articleConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        return config
    }

    private let makeConfiguration: () -> WKWebViewConfiguration
    private var warm: WKWebView?
    private var refillTask: Task<Void, Never>?

    init(makeConfiguration: @escaping () -> WKWebViewConfiguration) {
        self.makeConfiguration = makeConfiguration
    }

    private var launchWarmTask: Task<Void, Never>?

    /// The launch path: never blocks the first screen. Creating the first WKWebView on the main
    /// thread loaded WebKit's libraries there (a 0.6 s freeze ~0.5 s after launch, Air simulator
    /// 2026-12-18, stack `dyld <- ReaderWebViewPool.warmUp`). So: wait until the first screen has
    /// settled, load WebKit's libraries on a background thread, then make the view (now cheap).
    /// An article opened before that still works: `take()` makes a fresh view.
    func warmUpAfterLaunch(settle: Duration = .seconds(1.5), thenWait: Duration = .milliseconds(300)) {
        guard warm == nil, launchWarmTask == nil else { return }
        launchWarmTask = Task { [weak self] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) { ReaderWebViewPool.preloadWebKit() }.value
            try? await Task.sleep(for: thenWait)
            guard !Task.isCancelled, let self else { return }
            self.launchWarmTask = nil
            self.warmUp()
        }
    }

    /// Maps WebKit and its dependencies into the process, off the main thread.
    nonisolated static func preloadWebKit() {
        _ = dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW | RTLD_GLOBAL)
        _ = NSClassFromString("WKWebView")
    }

    /// Starts a web view (and with it WebKit's processes) if none is waiting. Cheap to repeat.
    func warmUp() {
        guard warm == nil else { return }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: makeConfiguration())
        // A tiny page is enough to launch and attach the web-content process.
        view.loadHTMLString("<!doctype html><meta name=viewport content='width=device-width'><body></body>", baseURL: nil)
        warm = view
    }

    /// The warm view if there is one (else a new one), and a refill for the next open.
    func take() -> WKWebView {
        let view = warm ?? WKWebView(frame: .zero, configuration: makeConfiguration())
        warm = nil
        scheduleRefill()
        return view
    }

    /// Frees the waiting view (memory warning); the next open warms a new one.
    func drain() {
        launchWarmTask?.cancel()
        launchWarmTask = nil
        refillTask?.cancel()
        refillTask = nil
        warm = nil
    }

    private func scheduleRefill() {
        refillTask?.cancel()
        refillTask = Task { [weak self] in
            // After the opening animation, so the new process never competes with it.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.warmUp()
        }
    }
}
