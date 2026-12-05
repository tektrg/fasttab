import Foundation
import AppKit
import Combine
import IndieCommandBar
import IndieEdgeReveal
import IndieEdgeRevealUI
import IndieHangLog
import SwiftUI

/// `EdgeRevealStyle` itself lives in IndieLibKit (`IndieEdgeReveal`); its `rawValue` is the
/// persisted `FastTab.edgeReveal.style` value (`off`/`notch`/`leftEdge`/`rightEdge` predate
/// the move and are unchanged) — do not rename without a migration.
/// How the current open was triggered, and where the pointer was: the ONE owner of that state.
/// `AppState.showCommandBar` sets it before the card is shown; the card (`ContentView`), the
/// click-away test and the hover-dismiss box all read `position`, so they never disagree.
/// - Hover open (`EdgeRevealCoordinator`): the hover spot's own anchor, placed at the pointer.
/// - Shortcut / menu bar / dock open: the saved Position (Settings > Appearance), or a card on
///   the pointer when "Follow the mouse" is chosen.
@MainActor
final class CommandBarOpenSession: ObservableObject {
    static let shared = CommandBarOpenSession()

    @Published private(set) var source: CommandBarOpenSource = .keyboard
    /// Pointer (AppKit screen point, y up) when this open started.
    @Published private(set) var pointer: CGPoint?

    private init() {}

    /// `revealStyle` non-nil = a hover open from that spot.
    func begin(revealStyle: EdgeRevealStyle?, pointer: CGPoint = NSEvent.mouseLocation) {
        source = Self.source(revealStyle: revealStyle)
        self.pointer = pointer
    }

    nonisolated static func source(revealStyle: EdgeRevealStyle?) -> CommandBarOpenSource {
        revealStyle.map { .hover($0) } ?? .keyboard
    }

    /// Anchor + follow-the-pointer flag for this open, from the settings saved now.
    var position: CommandBarResolvedPosition {
        CommandBarAppearance.load().resolvedAnchor(opening: source)
    }
}

extension EdgeRevealStyle {
    /// The spots the onboarding step offers: the original four, which its
    /// hero art and layout were designed for. Settings offers every case.
    static let onboardingChoices: [EdgeRevealStyle] = [.off, .notch, .leftEdge, .rightEdge]
}

/// UserDefaults-backed observable setting for the hover-reveal trigger.
///
/// Defaulting rule: a background mouse-position listener is new behavior, so
/// it should not silently switch on for people who already set FastTab up
/// before this feature existed. We tell "new" from "existing" by checking
/// whether onboarding (`FastTabOnboarding`) was already finished
/// the first time this store reads its value — existing
/// users default to `.off`, fresh installs default to `.notch`.
@MainActor
final class EdgeRevealStore: ObservableObject {
    static let shared = EdgeRevealStore()

    /// Shared storage (IndieLibKit `EdgeRevealStyleSetting`); the key is unchanged.
    static let setting = EdgeRevealStyleSetting(key: "FastTab.edgeReveal.style")

    @Published private(set) var style: EdgeRevealStyle

    init(defaults: UserDefaults = .standard) {
        let isExistingUser = FastTabOnboarding.isCompleted(in: defaults)
        style = Self.setting.load(from: defaults, fallback: isExistingUser ? .off : .notch)
    }

    func update(_ style: EdgeRevealStyle) {
        guard style != self.style else { return }
        self.style = style
        Self.setting.save(style)
    }
}

/// Arms the SwiftUI-native grow-from-edge reveal animation played when the
/// command bar opens via hover (not the keyboard shortcut or menu bar icon,
/// which appear instantly). `ContentView` observes `token` rather than
/// `anchor` because the anchor is often unchanged between two consecutive
/// hover-opens, and a `@Published` value only republishes SwiftUI observers
/// on a real change — the token's job is purely to force a fresh trigger
/// every time regardless of whether the anchor moved.
@MainActor
final class CommandBarRevealTrigger: ObservableObject {
    static let shared = CommandBarRevealTrigger()

    @Published private(set) var token: Int = 0

    private init() {}

    func fire() {
        token += 1
    }
}

/// The bar's open/close motion: the ONE owner, driven by `AppState` in the same turn the window is
/// ordered front / about to be ordered out (a SwiftUI `onChange` started it ~0.4 s late).
///
/// Edge and notch opens run on the window server (`EdgeRevealLayerMotion`): the whole spring is
/// handed to Core Animation up front, so a busy main thread (disk, iCloud, the first heavy layout)
/// can no longer park the bar at the notch-sized sliver on the way out or on the way back in
/// (owner reports 2026-12-05). SwiftUI keeps the card at full size the whole time.
/// A floating card has no edge to grow from; it keeps the SwiftUI fade-and-grow (`depth`/`spread`).
@MainActor
final class CommandBarRevealProgress: ObservableObject {
    static let shared = CommandBarRevealProgress()

    /// SwiftUI-driven progress: floating cards only. 1 for every edge/notch open.
    @Published private(set) var depth: Double = 1
    @Published private(set) var spread: Double = 1
    /// False only while a hover open is growing: the heavy results list waits for the motion to land,
    /// so the card's first layout is cheap and draws before the grow is over.
    @Published private(set) var contentMounted = true
    /// Last laid-out card size, reported by `ContentView`; sizes the sliver of the next open.
    var surfaceSize: CGSize = .zero
    /// Bumped by every call so a late completion never undoes a newer motion.
    private var generation = 0
    private var isClosing = false

    /// The edge motion in flight or held (window on screen), so the collapse retraces it.
    private struct EdgeMotion {
        let view: NSView
        let pivot: CGPoint
        let sliver: CGSize
    }
    private var edgeMotion: EdgeMotion?

    private init() {}

    private var isAnimated: Bool {
        EdgeRevealAnimationSetting.standard
            .transition(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion).isAnimated
    }

    /// Full size now, no motion (shortcut / menu-bar opens, animation off, Reduce Motion).
    /// `edge`: where an edge-anchored bar would collapse into (view, pivot, sliver), so its close
    /// still runs on the window server.
    func snapFull(edge: (view: NSView, pivot: CGPoint, sliver: CGSize)? = nil) {
        begin()
        mountContent()
        set(1)
        edgeMotion = edge.map { EdgeMotion(view: $0.view, pivot: $0.pivot, sliver: $0.sliver) }
        if let edge { EdgeRevealLayerMotion.reset(edge.view) }
    }

    /// Grows `view` (the window's root view) out of the hugged edge on the window server.
    /// `pivot`: the canvas point the card grows from (top-left origin). `sliver`: start scale.
    /// `sideways`: side edges and corners, where the depth spring runs horizontally.
    func growFromEdge(view: NSView, pivot: CGPoint, sliver: CGSize, sideways: Bool) {
        let wasCollapsing = isClosing && edgeMotion != nil
        begin()
        set(1)
        guard isAnimated else {
            edgeMotion = nil
            EdgeRevealLayerMotion.reset(view)
            mountContent()
            return
        }
        setContentMounted(false)
        let current = generation
        edgeMotion = EdgeMotion(view: view, pivot: pivot, sliver: sliver)
        Breadcrumb.note("hover open: grow start")
        EdgeRevealLayerMotion.animate(
            view, pivot: pivot,
            from: wasCollapsing ? nil : sliver,   // reopened mid-collapse: turn around where it is
            to: CGSize(width: 1, height: 1),
            xSpring: sideways ? EdgeRevealMotion.depthSpringCurve : EdgeRevealMotion.spreadSpringCurve,
            ySpring: sideways ? EdgeRevealMotion.spreadSpringCurve : EdgeRevealMotion.depthSpringCurve
        ) { [weak self] in
            guard let self, self.generation == current else { return }
            Breadcrumb.note("hover open: content mount")
            self.mountContent()
        }
    }

    /// Floating card: fades and grows in on SwiftUI springs (no edge to grow from).
    func fadeIn() {
        begin()
        edgeMotion = nil
        guard isAnimated else { return set(1) }
        let current = generation
        set(0)
        // Next turn, so the window's first frame is drawn at the start state.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == current else { return }
            withAnimation(EdgeRevealMotion.spreadSpring) { self.spread = 1 }
            withAnimation(EdgeRevealMotion.depthSpring) { self.depth = 1 }
        }
    }

    /// One quicker spring back into the edge (from wherever the bar is now), then `completion`
    /// (orders the window out). The motion runs on the window server, so it cannot stall half-way.
    func close(completion: @escaping @MainActor () -> Void) {
        guard !isClosing else { return }   // a second dismiss path while one is running
        generation += 1
        isClosing = true
        mountContent()
        let current = generation
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, self.generation == current else { return }
            self.isClosing = false
            completion()
            // Window is off screen now: drop the held sliver so the next open starts clean.
            if let motion = self.edgeMotion { EdgeRevealLayerMotion.reset(motion.view) }
            self.edgeMotion = nil
            self.set(1)
        }
        guard isAnimated else { return finish() }
        if let motion = edgeMotion {
            Breadcrumb.note("hide: collapse start")
            EdgeRevealLayerMotion.animate(
                motion.view, pivot: motion.pivot, to: motion.sliver,
                xSpring: EdgeRevealMotion.dismissSpringCurve, ySpring: EdgeRevealMotion.dismissSpringCurve
            ) { finish() }
            return
        }
        // Floating card (SwiftUI path).
        withAnimation(EdgeRevealMotion.dismissSpring, completionCriteria: .removed) {
            depth = 0
            spread = 0
        } completion: { finish() }
    }

    private func begin() {
        generation += 1
        isClosing = false
    }

    private func mountContent() { setContentMounted(true) }

    private func setContentMounted(_ value: Bool) {
        guard contentMounted != value else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { contentMounted = value }
    }

    private func set(_ value: Double) {
        guard depth != value || spread != value else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            depth = value
            spread = value
        }
    }
}
