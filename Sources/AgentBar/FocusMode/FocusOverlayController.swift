import AppKit
import SwiftUI
import IndieCommandBar

/// Focus mode's window: one borderless panel covering the screen under the pointer ONLY (other
/// screens untouched), above every window and full-screen app (`.canJoinAllSpaces`,
/// `.fullScreenAuxiliary`, one level above the AgentBar panel). Blur (an `NSVisualEffectView`
/// behind the SwiftUI dim) + black 45%/60% dim + the centred card. Fades in over 180ms (card
/// 0.98→1; Reduce Motion: crossfade only). Non-activating like the AgentBar panel, but becomes KEY
/// so the keys below work; a text box appearing activates the app through the shared
/// `TextInputActivation` (gotcha 12), same as the panel and the corner card.
///
/// Keys (a local monitor): ↑/↓ options · 1–9 pick · ↩ answer · ⌘←/⌘→ agents · ⌘↩ go to agent (pauses) ·
/// Esc exit. Esc, ⌘←/⌘→ and ⌘↩ work even while a text box has the keyboard; everything else
/// (↩ sends, arrows, digits) is the box's while typing.
@MainActor
final class FocusOverlayController {
    static let level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    static let fadeSeconds: TimeInterval = 0.18

    private let model: AgentPanelModel
    private let activation: TextInputActivation
    private var panel: CommandBarPanel?
    private var session: FocusSession?
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var swipe = FocusSwipe()
    private var observers: [NSObjectProtocol] = []

    /// Called with true when Focus mode opens and false when it closes (the corner tab steps aside).
    var onVisibilityChange: (Bool) -> Void = { _ in }
    /// ⌘↩ / Go to: switch to the agent through the list's path (`AgentSwitchCoordinator`), failures
    /// returned rather than surfaced in the panel. Focus mode pauses first.
    var onGoTo: (AgentSnapshot) async -> AgentSwitchCoordinator.Outcome = { _ in .switched }
    private var pauseExpiry: Task<Void, Never>?

    init(model: AgentPanelModel, activation: TextInputActivation) {
        self.model = model
        self.activation = activation
    }

    var isVisible: Bool { panel != nil }
    /// Hidden by Go to agent, resumable (`show()` brings it back on the same agent, or the next).
    var isPaused: Bool { panel == nil && session?.isPaused == true }

    /// Opens Focus mode: resumes a paused visit (younger than `FocusSession.pauseExpirySeconds`), else a
    /// fresh one. With nothing in the queue it shows "All clear" briefly and closes.
    func show() {
        guard panel == nil else { return }
        pauseExpiry?.cancel()
        if let paused = session, paused.isPaused, !paused.isPauseExpired(at: Date()) {
            paused.resume()
            present(paused)
            return
        }
        session?.end()
        model.resetForShow()
        let session = FocusSession(model: model)
        session.onExit = { [weak self] in self?.hide() }
        session.onPause = { [weak self] in self?.pauseForJump() }
        session.onGoTo = { [weak self] agent in await self?.onGoTo(agent) ?? .switched }
        session.onGoToFailed = { [weak self] in
            guard let self, let session = self.session, self.panel == nil else { return }
            self.pauseExpiry?.cancel()
            self.present(session)
        }
        self.session = session
        present(session)
    }

    private func present(_ session: FocusSession) {

        let screen = Self.screenUnderPointer()
        let panel = Self.makePanel(frame: screen.frame)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let root = FocusOverlayView(session: session, reduceMotion: reduceMotion, onExit: { [weak self] in self?.hide() })
        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: screen.frame.size))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.autoresizingMask = [.width, .height]
        let host = NSHostingView(rootView: root)
        host.frame = blur.bounds
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)
        panel.contentView = blur
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeSeconds
            panel.animator().alphaValue = 1
        }
        self.panel = panel
        startKeyMonitor()
        startScrollMonitor()
        startObservers()
        activation.panelDidShow()
        onVisibilityChange(true)
    }

    func hide(restoringFocus: Bool = true, isAgentSwitch: Bool = false) {
        guard let panel else { return }
        pauseExpiry?.cancel()
        self.panel = nil
        stopKeyMonitor()
        stopScrollMonitor()
        stopObservers()
        session?.end()
        session = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeSeconds
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { panel.orderOut(nil) }
        })
        activation.panelDidHide(restoringFocus: restoringFocus, handingOffToAgentSwitch: isAgentSwitch)
        onVisibilityChange(false)
    }

    /// Go to agent: the window goes, the session stays (paused) until resumed or it expires.
    private func pauseForJump() {
        guard let panel else { return }
        self.panel = nil
        stopKeyMonitor()
        stopScrollMonitor()
        stopObservers()
        panel.orderOut(nil)   // at once: the agent's app must not come up under the overlay
        activation.panelDidHide(restoringFocus: false, handingOffToAgentSwitch: true)
        onVisibilityChange(false)
        pauseExpiry?.cancel()
        pauseExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(FocusSession.pauseExpirySeconds))
            guard !Task.isCancelled, let self, self.panel == nil else { return }
            self.session?.end()
            self.session = nil
        }
    }

    // MARK: - Keys

    private func startKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            nonisolated(unsafe) let keyEvent = event
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let panel = self.panel, keyEvent.window === panel else { return false }
                return self.handle(keyEvent, in: panel)
            }
            return consumed ? nil : event
        }
    }

    private func stopKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: - Swipe (two-finger left/right moves between agents)

    private func startScrollMonitor() {
        guard scrollMonitor == nil else { return }
        swipe.reset()
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            nonisolated(unsafe) let scrollEvent = event
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let panel = self.panel, scrollEvent.window === panel else { return false }
                return self.handleScroll(scrollEvent)
            }
            return consumed ? nil : event
        }
    }

    private func stopScrollMonitor() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        swipe.reset()
    }

    private func handleScroll(_ event: NSEvent) -> Bool {
        guard let session, session.phase == .showing else {
            swipe.reset()
            return false
        }
        let deltaX = FocusSwipe.normalizedDeltaX(
            scrollingDeltaX: event.scrollingDeltaX,
            isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
        )
        let result = swipe.handleEvent(
            deltaX: deltaX,
            deltaY: event.scrollingDeltaY,
            began: event.phase.contains(.began),
            touchEnded: event.phase.contains(.ended),
            momentumEnded: event.momentumPhase.contains(.ended),
            cancelled: event.phase.contains(.cancelled) || event.momentumPhase.contains(.cancelled),
            isMomentum: !event.momentumPhase.isEmpty
        )
        switch result.direction {
        case .previous: session.moveBack()
        case .next: session.moveForward()
        case nil: break
        }
        return result.consumed
    }

    /// True when the key was Focus mode's.
    private func handle(_ event: NSEvent, in panel: NSPanel) -> Bool {
        guard let session else { return false }
        let key = FocusKey(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
                           modifiers: event.modifierFlags.intersection([.command, .option, .control, .shift]))
        let isTyping = panel.firstResponder is NSTextView
        guard let action = FocusKey.action(for: key, isTyping: isTyping) else { return false }
        switch action {
        case .exit:
            hide()
        case .openTerminal:
            session.goToAgent()
        case .previousAgent:
            session.moveBack()
        case .nextAgent:
            session.moveForward()
        case .move, .pick, .space, .enter:
            if session.phase != .allClear, session.openForm != nil {
                if action == .enter, event.isARepeat { return true }
                session.handleFormKey(action)
                return true
            }
            return handleCardKey(action, event: event, session: session)
        }
        return true
    }

    private func handleCardKey(_ action: FocusKey.Action, event: NSEvent, session: FocusSession) -> Bool {
        switch action {
        case .move(let step):
            if session.phase == .allClear { return true }
            if model.answer.isOpen || model.permission.isOpen { model.moveSelectionOrAnswerHighlight(by: step) }
        case .pick(let number):
            if model.answer.isOpen || model.permission.isOpen { model.handleCardDigit(number) }
        case .space:
            if model.answer.isOpen { model.answer.handle(.space) }
        case .enter:
            if session.phase == .allClear { hide(); return true }
            if model.isCardOpen, !event.isARepeat { model.activateSelected() }
        default:
            break
        }
        return true
    }

    // MARK: - Activation (dictation into a card text box)

    private func startObservers() {
        let center = NotificationCenter.default
        let appeared = center.addObserver(forName: AnswerTextView.didAppearNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.panel != nil { self?.activation.textInputAppeared() } }
        }
        observers = [appeared]
    }

    private func stopObservers() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    // MARK: - Window

    static func screenUnderPointer() -> NSScreen {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private static func makePanel(frame: NSRect) -> CommandBarPanel {
        let panel = CommandBarPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "AgentBar Focus"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.setFrame(frame, display: false)
        return panel
    }
}

/// Focus mode's key map (pure, unit-tested).
struct FocusKey: Equatable {
    enum Action: Equatable {
        case exit
        case openTerminal
        case previousAgent
        case nextAgent
        case move(Int)
        case pick(Int)
        case space
        case enter
    }

    static let returnKeyCode: UInt16 = 36
    static let keypadEnterKeyCode: UInt16 = 76
    static let escapeKeyCode: UInt16 = 53
    static let leftKeyCode: UInt16 = 123
    static let rightKeyCode: UInt16 = 124
    static let downKeyCode: UInt16 = 125
    static let upKeyCode: UInt16 = 126
    static let spaceKeyCode: UInt16 = 49

    let keyCode: UInt16
    let characters: String
    let modifiers: NSEvent.ModifierFlags

    static func == (lhs: FocusKey, rhs: FocusKey) -> Bool {
        lhs.keyCode == rhs.keyCode && lhs.characters == rhs.characters && lhs.modifiers == rhs.modifiers
    }

    /// Nil = not Focus mode's: the key goes on to the window (a text box, a button).
    /// While a text box has the keyboard only Esc, ⌘←/⌘→ and ⌘↩ are taken (↩, arrows, digits are the box's).
    static func action(for key: FocusKey, isTyping: Bool) -> Action? {
        let isReturn = key.keyCode == returnKeyCode || key.keyCode == keypadEnterKeyCode
        // Focus mode's own keys win in EVERY state, a focused text box included: a Message card
        // opens with its box focused, and handing it Esc / ⌘← / ⌘→ left the overlay stuck (Esc
        // closed the card, which Focus mode reopened at once; ⌘←/⌘→ only moved the caret).
        if isReturn, key.modifiers == .command { return .openTerminal }
        if key.keyCode == escapeKeyCode, key.modifiers.subtracting(.shift).isEmpty { return .exit }
        if key.modifiers == .command {
            switch key.keyCode {
            case leftKeyCode: return .previousAgent
            case rightKeyCode: return .nextAgent
            default: return nil
            }
        }
        if isTyping { return nil }   // plain ↩ (send), arrows, digits: the box's
        guard key.modifiers.subtracting(.shift).isEmpty else { return nil }
        switch key.keyCode {
        case upKeyCode: return .move(-1)
        case downKeyCode: return .move(1)
        case spaceKeyCode: return .space
        case _ where isReturn: return .enter
        default:
            if key.modifiers.isEmpty, let number = Int(key.characters), (1...9).contains(number) { return .pick(number) }
            return nil
        }
    }
}

/// Focus mode's two-finger horizontal swipe detector (pure, unit-tested): wraps the shared
/// `CommandBarViewFlick` so one horizontal gesture steps one agent (or bumps at either end),
/// vertical scrolling passes through untouched, and post-switch momentum is swallowed.
struct FocusSwipe: Sendable {
    enum Direction: Equatable, Sendable {
        case previous
        case next
    }

    private var flick = CommandBarViewFlick()

    mutating func reset() { flick.reset() }

    mutating func handleEvent(
        deltaX: CGFloat,
        deltaY: CGFloat,
        began: Bool,
        touchEnded: Bool,
        momentumEnded: Bool,
        cancelled: Bool,
        isMomentum: Bool
    ) -> (direction: Direction?, consumed: Bool) {
        let result = flick.handleEvent(
            deltaX: deltaX,
            deltaY: deltaY,
            began: began,
            touchEnded: touchEnded,
            momentumEnded: momentumEnded,
            cancelled: cancelled,
            isMomentum: isMomentum,
            current: 0,
            ordered: [-1, 0, 1]
        )
        let direction: Direction? = switch result.target {
        case -1: .previous
        case 1: .next
        default: nil
        }
        return (direction, result.consumed)
    }

    /// Physical swipe direction independent of the user's macOS natural-scrolling setting:
    /// fingers moving left → negative (next agent), fingers moving right → positive (previous agent).
    static func normalizedDeltaX(scrollingDeltaX: CGFloat, isDirectionInvertedFromDevice: Bool) -> CGFloat {
        let multiplier: CGFloat = isDirectionInvertedFromDevice ? -1 : 1
        return -scrollingDeltaX * multiplier
    }
}
