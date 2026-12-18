import AppKit
import SwiftUI
import IndieCommandBar
import IndieEdgeReveal

/// The corner tab's window: a small non-activating panel, configured like the main panel (same
/// level, same behaviour over full-screen apps). As the pill it never takes keyboard focus at all;
/// as a card it can become key, but only when a control inside it actually needs it (a text field
/// clicked for "Other"/feedback), never from a plain click on a button or option row
/// (`becomesKeyOnlyIfNeeded`, `TabPanel.canBecomeKey`) — so a card sitting there passively never
/// steals the keyboard from whatever the user is doing elsewhere. Slides its content in and out;
/// thin AppKit glue.
@MainActor
final class CornerTabWindowController {
    static let slideSeconds: TimeInterval = 0.25
    /// Lets the off-screen starting position render before the slide-in begins.
    private static let slideInDelaySeconds: TimeInterval = 0.03

    private let state = CornerTabViewState()
    private let panel: NSPanel
    private let model: AgentPanelModel
    /// The panel's dragged size per display: the card opens at it (`CornerTabPlacement.cardSize`).
    private let sizeStore: AgentPanelSizeStore
    private let onBack: () -> Void
    private var escMonitor: Any?
    /// Where the tab sits (the hover spot); decides its edge, corner and slide direction.
    private(set) var spot: EdgeRevealStyle = .bottomRightCorner
    /// Invalidates a pending "order out after sliding" when the tab comes back.
    private var hideGeneration = 0

    init(
        model: AgentPanelModel, onClick: @escaping () -> Void, onDismiss: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void, sizeStore: AgentPanelSizeStore = AgentPanelSizeStore()
    ) {
        panel = Self.makePanel()
        self.model = model
        self.sizeStore = sizeStore
        onBack = onClick
        let host = NSHostingController(
            rootView: CornerTabView(
                state: state, model: model, onOpenPanel: onClick, onDismiss: onDismiss, onOpenSettings: onOpenSettings
            )
        )
        host.sizingOptions = []
        panel.contentViewController = host
        // Esc on the card (once it is key: a text box was clicked) = its "‹ Back". A text box keeps its
        // own Esc (leave typing first), like the panel's card.
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            nonisolated(unsafe) let keyEvent = event
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, keyEvent.window === self.panel, self.state.mode == .card,
                      CornerCardKeys.isBack(keyCode: keyEvent.keyCode, modifiers: keyEvent.modifierFlags,
                                            isTyping: self.panel.firstResponder is NSTextView)
                else { return false }
                self.onBack()
                return true
            }
            return consumed ? nil : event
        }
    }

    /// Moves the tab to another spot; a tab already on screen jumps there without sliding.
    func setSpot(_ newSpot: EdgeRevealStyle) {
        guard newSpot != spot else { return }
        spot = newSpot
        state.slide = CornerTabSlide(spot: newSpot)
        guard panel.isVisible else { return }
        panel.setFrame(
            state.mode == .card
                ? CornerTabPlacement.cardWindowFrame(in: screenFrame(), spot: newSpot, size: state.cardSize)
                : CornerTabPlacement.windowFrame(in: screenFrame(), spot: newSpot),
            display: true
        )
    }

    /// The window's frame while it is on screen.
    var frame: CGRect? { panel.isVisible ? panel.frame : nil }

    /// A fresh pill appearance (the window was hidden): always slides in.
    func show(_ content: CornerTabContent) {
        showPill(content)
    }

    /// The pill is already up (or, having just been a card, needs to become one): a plain text
    /// refresh needs no animation; a mode change is shown like a fresh appearance.
    func update(_ content: CornerTabContent) {
        guard state.mode == .card else {
            state.content = content
            return
        }
        showPill(content)
    }

    /// A fresh card appearance (the window was hidden): always slides in.
    func showCard() {
        hideGeneration += 1
        state.mode = .card
        state.isSlidIn = false
        panel.hasShadow = true
        let screen = SummonScreen.screen()
        let visibleFrame = screen?.visibleFrame ?? screenFrame()
        let displayKey = SummonScreen.displayKey(for: screen, fallbackFrame: visibleFrame)
        state.cardSize = CornerTabPlacement.cardSize(
            for: AgentPanelResize.clamped(sizeStore.size(forDisplay: displayKey), in: visibleFrame),
            maxVisibleRows: model.listSettings.maxVisibleRows, in: visibleFrame
        )
        present(frame: CornerTabPlacement.cardWindowFrame(in: visibleFrame, spot: spot, size: state.cardSize))
    }

    /// The card is already up: its content follows the model on its own, nothing to do. Only a
    /// mode change (the pill was showing instead) needs the fresh-appearance treatment.
    func updateCard() {
        guard state.mode == .pill else { return }
        showCard()
    }

    private func showPill(_ content: CornerTabContent) {
        hideGeneration += 1
        state.mode = .pill
        state.content = content
        state.isSlidIn = false
        panel.hasShadow = false
        present(frame: CornerTabPlacement.windowFrame(in: screenFrame(), spot: spot))
    }

    private func screenFrame() -> CGRect {
        SummonScreen.visibleFrame(fallback: NSScreen.main?.visibleFrame ?? .zero)
    }

    private func present(frame: CGRect) {
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        let generation = hideGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.slideInDelaySeconds) { [weak self] in
            guard let self, generation == hideGeneration else { return }
            slide(in: true)
        }
    }

    func slideOut() {
        hideGeneration += 1
        let generation = hideGeneration
        slide(in: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.slideSeconds + 0.05) { [weak self] in
            guard let self, generation == hideGeneration else { return }
            panel.orderOut(nil)
        }
    }

    /// No animation: used when the panel takes the tab's place.
    func removeNow() {
        hideGeneration += 1
        state.isSlidIn = false
        panel.orderOut(nil)
    }

    private func slide(in slidesIn: Bool) {
        // Reduce Motion: appear and disappear without travelling.
        let animation: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil : .easeOut(duration: Self.slideSeconds)
        withAnimation(animation) { state.isSlidIn = slidesIn }
    }

    private static func makePanel() -> NSPanel {
        let panel = TabPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "AgentBar corner tab"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.becomesKeyOnlyIfNeeded = true
        panel.configureCommandBarOverlayBehavior()
        return panel
    }
}

/// Never main; can become key, but `becomesKeyOnlyIfNeeded` (set on the instance above) means a
/// plain click on the pill or a card's buttons/option rows never triggers it — only a control that
/// itself demands key status (a text field's `becomeFirstResponder`) does. `.nonactivatingPanel`
/// (the style mask) keeps even that from activating the app on its own.
private final class TabPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The corner card's own keys. Pure (`CornerCardSizeTests`).
enum CornerCardKeys {
    /// Plain Esc while no text box has the keyboard: back to the list (the card's "‹ Back").
    static func isBack(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isTyping: Bool) -> Bool {
        keyCode == 53 && !isTyping && modifiers.intersection([.command, .option, .control, .shift]).isEmpty
    }
}
