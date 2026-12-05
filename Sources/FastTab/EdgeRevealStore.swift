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

/// The bar's open/close progress (0 = collapsed sliver, 1 = full size): the ONE owner, driven by
/// `AppState` itself rather than by a SwiftUI `onChange`. A freshly shown window spends its first
/// SwiftUI passes on a heavy layout; an `onChange`-started spring began only after those (about
/// 0.4 s after the window appeared), so the bar sat at the notch-sized sliver, then grew. Setting the
/// target in the same turn as ordering the window front lets the first pass already carry the
/// spring. A closed bar rests collapsed so that target is a real change.
@MainActor
final class CommandBarRevealProgress: ObservableObject {
    static let shared = CommandBarRevealProgress()

    @Published private(set) var depth: Double = 0
    @Published private(set) var spread: Double = 0
    /// False only while a hover open is growing: the heavy results list waits for the spring to land.
    @Published private(set) var contentMounted = true
    /// Bumped by every call so a late hop or completion never undoes a newer motion.
    private var generation = 0
    private var isClosing = false

    private init() {}

    private var isAnimated: Bool {
        EdgeRevealAnimationSetting.standard
            .transition(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion).isAnimated
    }

    /// Full size now, no motion (shortcut / menu-bar opens, animation off, Reduce Motion).
    func snapFull() {
        generation += 1
        isClosing = false
        mountContent()
        set(1)
    }

    /// Grows out of the sliver in one continuous spring.
    /// `gatesContent`: hold the results list back until the spring lands (edge/notch hover opens).
    func open(gatesContent: Bool) {
        generation += 1
        isClosing = false
        guard isAnimated else { mountContent(); return set(1) }
        let current = generation
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { contentMounted = !gatesContent }
        if EdgeRevealMotion.restsCollapsed(depth: depth, spread: spread) {
            springOpen(generation: current)
            return
        }
        // Not collapsed (first open, or the last close was instant): snap to the sliver, spring next turn.
        set(0)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == current else { return }
            self.springOpen(generation: current)
        }
    }

    private func mountContent() {
        guard !contentMounted else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { contentMounted = true }
    }

    /// One quicker spring back into the edge, then `completion` once the motion has really stopped
    /// (`.removed`: a spring's logical end would cut its tail off). The bar stays collapsed.
    func close(completion: @escaping @MainActor () -> Void) {
        guard !isClosing else { return }   // a second dismiss path while one is running
        isClosing = true
        generation += 1
        mountContent()
        let current = generation
        guard isAnimated else { isClosing = false; return completion() }
        withAnimation(.spring(duration: 0.24, bounce: 0), completionCriteria: .removed) {
            depth = 0
            spread = 0
        } completion: { [weak self] in
            guard let self, self.generation == current else { return }
            self.isClosing = false
            completion()
        }
    }

    private func springOpen(generation current: Int) {
        Breadcrumb.note("hover open: spring start")
        withAnimation(CommandBarLayout.revealSpreadSpring) { spread = 1 }
        // Mount the list when the depth spring is done (`.removed`: after its tail).
        withAnimation(CommandBarLayout.revealDepthSpring, completionCriteria: .removed) {
            depth = 1
        } completion: { [weak self] in
            guard let self, self.generation == current else { return }
            Breadcrumb.note("hover open: content mount")
            self.mountContent()
        }
    }

    private func set(_ value: Double) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            depth = value
            spread = value
        }
    }
}

/// Arms the SwiftUI-native shrink-to-edge animation played on every dismiss
/// (regardless of how the bar was opened, or which of the several dismiss
/// paths — Escape, outside click, hover-away, picking a result — triggered
/// it). `AppState.hideCommandBar()` fires this instead of ordering the window
/// out directly, so the window stays on screen for the shrink; `ContentView`
/// orders it out itself once the animation finishes, via
/// `AppState.finishHidingAfterDismissAnimation()`.
@MainActor
final class CommandBarDismissTrigger: ObservableObject {
    static let shared = CommandBarDismissTrigger()

    @Published private(set) var token: Int = 0

    private init() {}

    func fire() {
        token += 1
    }
}
