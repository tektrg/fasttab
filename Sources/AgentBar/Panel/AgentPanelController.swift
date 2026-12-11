import AppKit
import SwiftUI
import Combine
import IndieCommandBar
import IndieEdgeReveal

/// Owns the floating panel: builds it, places it on the screen the cursor is
/// on, keeps its height in step with the content, and hides it on Esc or a
/// click outside. The panel is exactly the size of its content (unlike
/// FastTab's screen-sized canvas), so a click outside it never reaches it;
/// a global mouse monitor turns that click into a dismissal instead.
@MainActor
final class AgentPanelController {
    let model: AgentPanelModel
    private let panel: CommandBarPanel
    private var placementFrame = NSScreen.main?.visibleFrame ?? .zero
    private var outsideClickMonitor: Any?
    private var sizeSubscription: AnyCancellable?
    private var pagesSubscription: AnyCancellable?
    private var scrollMonitor: Any?
    /// Keys for the ⌘K menu while it is open (`RowKeyMenu`) and Tab for the peek tabs, before any text field sees them.
    private var keyMenuMonitor: Any?
    private var flick = CommandBarViewFlick()
    private let activation: TextInputActivation
    private var focusObservers: [NSObjectProtocol] = []
    /// Set while the panel was opened from the corner tab (gap 9): grow-from-corner + pointer-leave close.
    private var cornerZone: CGRect?
    /// The hover spot the panel was opened from (nil: shortcut, menu bar...).
    private var openedFromSpot: EdgeRevealStyle?
    private var leaveMonitor: CommandBarPointerLeaveMonitor?
    private var leaveGateSubscription: AnyCancellable?
    private var leaveTypingSubscription: AnyCancellable?
    /// Edge-drag resize (`AgentPanelResize`, shared `CommandBarResizableContainer`).
    private var resizeContainer: CommandBarResizableContainer?
    private let sizeStore: AgentPanelSizeStore
    /// The display the panel was opened on (`AgentPanelResize.displayKey`): its size is remembered per display.
    private var displayKey = ""
    /// The resolved width / list height when the current drag began; nil when not dragging.
    private var resizeStart: CGSize?
    /// A drag that moves the top or bottom: the list area shows at full height while it lasts, so the
    /// edge follows the pointer even when "Fit content" would keep a short list short.
    private var resizesVertically = false
    private var rowLimitSubscription: AnyCancellable?

    /// Fires with true after the panel is shown and false after it is hidden,
    /// however that happened (Esc, outside click, a switch).
    var onVisibilityChange: ((Bool) -> Void)?

    /// The gear / ⌘, was used; called after the panel has closed itself.
    var onOpenSettings: (() -> Void)?

    /// The summon shortcut's modifiers, read live: holding one holds a corner-opened panel.
    var shortcutModifiers: () -> NSEvent.ModifierFlags = { [] }

    init(model: AgentPanelModel, activation: TextInputActivation, sizeStore: AgentPanelSizeStore = AgentPanelSizeStore()) {
        self.model = model
        self.activation = activation
        self.sizeStore = sizeStore
        self.panel = Self.makePanel()
        let view = AgentPanelView(
            model: model,
            onClose: { [weak self] in self?.hide() },
            onOpenSettings: { [weak self] in
                self?.hide(restoringFocus: false)   // Settings takes the front itself
                self?.onOpenSettings?()
            }
        )
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []   // the window frame is ours, not the content's
        resizeContainer = panel.setResizableContent(host, handles: [], actions: CommandBarResizeActions(
            began: { [weak self] handle in self?.beginResize(handle) },
            dragged: { [weak self] handle, travel in self?.resize(handle, travel: travel) },
            ended: { [weak self] _ in self?.endResize() },
            reset: { [weak self] _ in self?.resetSize() }
        ))
        // Publishers emit before the property changes, so use the emitted values.
        sizeSubscription = Publishers.CombineLatest4(
            model.$presentation,
            model.$listSettings,
            model.$preview.map(\.isOpen).removeDuplicates(),
            Publishers.CombineLatest4(
                model.answer.$card.map { $0 != nil },
                model.permission.$card.map { $0 != nil },
                model.message.$card.map { $0 != nil },
                Publishers.CombineLatest3(
                    model.$query.map { [model] in AgentPanelMetrics.searchFieldLineCount(for: $0, width: model.panelWidth) }.removeDuplicates(),
                    model.$routingState.map { $0 != nil }.removeDuplicates(),
                    // Tagged: the chip gets its own row above the field (AgentPanelMetrics.tagRowHeight),
                    // and it does hide the list/status message below — a third, independent size input.
                    // New worker mode: step 1 (false) shows the folder list at full body height like a
                    // card; step 2 (true) collapses the body like a Tab-tag compose.
                    model.$taggedAgentID.map { $0 != nil }
                        .combineLatest(model.$newWorker.map { $0?.isComposing })
                        .removeDuplicates(by: ==)
                )
            )
        )
        .sink { [weak self] presentation, listSettings, isPeeking, cardsAndSearchArea in
            let (answerOpen, permissionOpen, messageOpen, searchArea) = cardsAndSearchArea
            let (searchFieldLineCount, showsRoutingRow, (isTagged, newWorkerComposing)) = searchArea
            self?.applySize(
                for: presentation, listSettings: listSettings, isPeeking: isPeeking,
                isAnswering: answerOpen || permissionOpen || messageOpen || newWorkerComposing == false,
                isCardOpen: answerOpen || permissionOpen || messageOpen,
                isComposing: isTagged || newWorkerComposing == true,
                searchFieldLineCount: searchFieldLineCount, showsRoutingRow: showsRoutingRow
            )
        }
        wirePageSizing()
        // "Rows before scrolling" changed in Settings: that choice wins over dragged heights.
        rowLimitSubscription = model.$listSettings.map(\.maxVisibleRows).removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.sizeStore.forgetHeights()
                self.model.panelSize.listHeight = nil
                self.applyCurrentSize()
            }
    }

    var isVisible: Bool { panel.isVisible }
    var frame: CGRect { panel.frame }

    /// The page strip / editor / New worker mode changed: re-size once the change has landed.
    private func wirePageSizing() {
        let changes = model.pages.$editor.map { $0 != nil }.removeDuplicates().map { _ in () }
            .merge(with: model.$newWorker.map { $0 != nil }.removeDuplicates().map { _ in () })
            // First view saved / last deleted: the strip appears or goes, so the height changes too.
            .merge(with: model.pages.store.$views.map(\.isEmpty).removeDuplicates().map { _ in () })
            // Slash-command rows appear / narrow as "/" is typed (read live in `applySize`).
            .merge(with: model.$query.map { _ in () })
        pagesSubscription = changes.receive(on: DispatchQueue.main).sink { [weak self] in self?.applyCurrentSize() }
    }

    /// `setsFrame: false` only measures: the height the panel would take now.
    @discardableResult
    private func applyCurrentSize(setsFrame: Bool = true) -> CGFloat {
        applySize(
            for: model.presentation, listSettings: model.listSettings,
            isPeeking: model.peek != nil,
            isAnswering: model.isCardOpen || model.newWorker?.isComposing == false,
            isCardOpen: model.isCardOpen,
            isComposing: model.taggedAgentID != nil || model.newWorker?.isComposing == true,
            searchFieldLineCount: AgentPanelMetrics.searchFieldLineCount(for: model.query, width: model.panelWidth),
            showsRoutingRow: model.routingState != nil,
            setsFrame: setsFrame
        )
    }

    // MARK: - Edge-drag resize

    private func beginResize(_ handle: CommandBarResizeHandle) {
        var listHeight = model.panelListHeight
        resizesVertically = handle.verticalSide != nil
        if resizesVertically {
            // A short "Fit content" list is under its cap: start from the height that shows, so the
            // edge stays under the pointer instead of jumping up to the cap.
            listHeight -= max(0, applyCurrentSize(setsFrame: false) - panel.frame.height)
        }
        resizeStart = CGSize(width: model.panelWidth, height: listHeight)
    }

    private func resize(_ handle: CommandBarResizeHandle, travel: CGVector) {
        guard let start = resizeStart else { return }
        let size = AgentPanelResize.resized(
            current: model.panelSize, start: start, handle: handle,
            pointerTravel: travel, anchor: resizeAnchor(), visibleFrame: placementFrame
        )
        guard size != model.panelSize || resizesVertically else { return }
        model.panelSize = size
        applyCurrentSize()
    }

    private func endResize() {
        resizeStart = nil
        resizesVertically = false
        sizeStore.save(model.panelSize, forDisplay: displayKey)
        applyCurrentSize()
    }

    /// Double-click on an edge: back to the default size on this display.
    private func resetSize() {
        resizeStart = nil
        resizesVertically = false
        model.panelSize = AgentPanelSize()
        sizeStore.save(model.panelSize, forDisplay: displayKey)
        applyCurrentSize()
    }

    /// The sides that stay put right now (Placement, or the hover spot the panel was drawn at).
    private func resizeAnchor(placement: CommandBarPlacement? = nil) -> CommandBarResizeAnchor {
        AgentPanelResize.anchor(placement: placement ?? model.listSettings.placement, drawnAtSpot: drawnAtSpot)
    }

    /// A horizontal two-finger swipe over the panel steps one page (shared `CommandBarViewFlick`).
    private func startScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            let isEnded = event.phase.contains(.ended) || event.phase.contains(.cancelled)
            guard self.model.canSwitchPages else {
                self.flick.reset()
                return event
            }
            let pages = self.model.pages
            if let target = self.flick.handleScroll(
                deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                isEnded: isEnded, isMomentum: event.momentumPhase != [],
                current: pages.activePage, ordered: pages.orderedPages
            ) {
                pages.select(target)
                return nil
            }
            return event
        }
    }

    /// While the ⌘K menu is open every key in the panel goes to it (Esc closes only the menu); the
    /// search field gets nothing until it closes. ⌘K itself toggles; other ⌘ shortcuts pass through.
    private func startKeyMenuMonitor() {
        guard keyMenuMonitor == nil else { return }
        keyMenuMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            // Peek: Tab toggles Last message / Terminal from either box; ←/→ pick a tab while the
            // focused box is empty (with text they move the caret) — `PeekKeyRouting`.
            if self.model.keyMenu == nil, self.model.peek != nil,
               let action = PeekKeyRouting.action(
                   keyCode: event.keyCode,
                   hasModifiers: !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                   focusedText: (self.panel.firstResponder as? NSText)?.string) {
                self.model.handlePeekKey(action)
                return nil
            }
            guard self.model.keyMenu != nil else { return event }
            let command = event.modifierFlags.contains(.command)
            let key = RowKeyMenu.key(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "", command: command)
            if command && key == .other { return event }
            self.model.handleKeyMenu(key)
            return nil
        }
    }

    private func stopKeyMenuMonitor() {
        if let keyMenuMonitor { NSEvent.removeMonitor(keyMenuMonitor) }
        keyMenuMonitor = nil
    }

    private func stopScrollMonitor() {
        guard let monitor = scrollMonitor else { return }
        NSEvent.removeMonitor(monitor)
        scrollMonitor = nil
    }

    /// `fromSpot`: opened from the hover spot (resting the pointer there, or clicking the corner tab
    /// that sits there). The panel grows out of that spot (shared `EdgeRevealAnimator`) and closes when
    /// the pointer leaves it while the search box is blank and nothing holds it
    /// (`holdsPanelAgainstPointerLeave`, open menus). The default spot (bottom-right corner) keeps the
    /// user's Placement setting; any other spot draws the panel at that spot (as Fast Tab does).
    /// Any other open (shortcut, menu bar, link) keeps today's behaviour.
    func show(fromSpot: EdgeRevealStyle? = nil) {
        EdgeRevealAnimator.interrupt(panel)
        model.resetForShow()
        let screen = SummonScreen.screen()
        placementFrame = screen?.visibleFrame ?? placementFrame
        displayKey = SummonScreen.displayKey(for: screen, fallbackFrame: placementFrame)
        model.panelSize = AgentPanelResize.clamped(sizeStore.size(forDisplay: displayKey), in: placementFrame)
        resizeStart = nil
        resizesVertically = false
        stopLeaveMonitor()
        if let fromSpot, let display = NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.main {
            cornerZone = CornerPanelLeave.zone(spot: fromSpot, displayFrame: display.frame)
            openedFromSpot = CornerTabPlacement.placementSpot(for: fromSpot)
        }
        applyCurrentSize()
        if let zone = cornerZone {
            let frame = panel.frame
            EdgeRevealAnimator.reveal(panel, to: frame, from: EdgeRevealGeometry.revealStartFrame(panelFrame: frame, zone: zone))
            startLeaveMonitor()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        startOutsideClickMonitor()
        startScrollMonitor()
        startKeyMenuMonitor()
        startFocusObservers()
        activation.panelDidShow()
        onVisibilityChange?(true)
    }

    /// `restoringFocus: false` when the caller brings another window to the front itself
    /// (Settings, an agent switch), so the previous app is not activated in between.
    /// `isAgentSwitch`: the hide is for an agent switch; if the switch fails and the panel returns, focus is
    /// still handed back correctly (`TextInputActivation`).
    func hide(restoringFocus: Bool = true, isAgentSwitch: Bool = false) {
        let wasVisible = panel.isVisible
        stopLeaveMonitor()
        stopOutsideClickMonitor()
        stopScrollMonitor()
        stopKeyMenuMonitor()
        stopFocusObservers()
        EdgeRevealAnimator.interrupt(panel)
        panel.orderOut(nil)
        activation.panelDidHide(restoringFocus: restoringFocus, handingOffToAgentSwitch: isAgentSwitch)
        if wasVisible { onVisibilityChange?(false) }
    }

    // MARK: - Corner open: pointer-leave close (gap 9)

    private func startLeaveMonitor() {
        let monitor = CommandBarPointerLeaveMonitor(hooks: .init(
            isSearchEmpty: { [model] in model.isSearchBoxEmptyForPointerLeave },
            isHeld: { [model] in model.holdsPanelAgainstPointerLeave },
            isPointerOutside: { [weak self] pointer in
                // Mid-drag the pointer may run past a panel held at its minimum size.
                guard let self, let zone = self.cornerZone, self.resizeContainer?.isResizing != true else { return false }
                return EdgeRevealGeometry.pointerHasLeft(pointer, panelFrame: self.panel.frame, zone: zone)
            },
            close: { [weak self] in self?.retreatToCorner() },
            isShortcutModifierHeld: { [weak self] flags in
                CornerPanelLeave.isShortcutModifierHeld(flags, shortcutModifiers: self?.shortcutModifiers() ?? [])
            }
        ))
        leaveMonitor = monitor
        monitor.start()
        // Typing stretches the wait; a gate opening (card closed, box cleared) re-checks at once.
        leaveGateSubscription = model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak monitor] _ in MainActor.assumeIsolated { monitor?.evaluate() } }
        leaveTypingSubscription = model.$query.dropFirst().removeDuplicates()
            .sink { [weak monitor] _ in MainActor.assumeIsolated { monitor?.noteTyping() } }
    }

    private func stopLeaveMonitor() {
        leaveMonitor?.stop()
        leaveMonitor = nil
        leaveGateSubscription = nil
        leaveTypingSubscription = nil
        cornerZone = nil
        openedFromSpot = nil
    }

    /// The pointer left: slide back into the corner, then finish hiding as any other close does.
    private func retreatToCorner() {
        guard panel.isVisible, let zone = cornerZone else { return }
        stopLeaveMonitor()
        stopOutsideClickMonitor()
        stopScrollMonitor()
        stopFocusObservers()
        let start = EdgeRevealGeometry.revealStartFrame(panelFrame: panel.frame, zone: zone)
        EdgeRevealAnimator.retreat(panel, to: start) { [weak self] in
            guard let self else { return }
            self.activation.panelDidHide(restoringFocus: true, handingOffToAgentSwitch: false)
            self.onVisibilityChange?(false)
        }
    }

    @discardableResult
    private func applySize(
        for presentation: AgentListPresentation,
        listSettings: AgentListSettings,
        isPeeking: Bool,
        isAnswering: Bool,
        isCardOpen: Bool = false,
        isComposing: Bool = false,
        searchFieldLineCount: Int = 1,
        showsRoutingRow: Bool = false,
        setsFrame: Bool = true
    ) -> CGFloat {
        // The dragged height (`AgentPanelResize`), else "rows before scrolling". From `listSettings`,
        // not the model's: a settings change arrives here before the model stores it.
        let maxListHeight = model.panelSize.listHeight
            ?? AgentPanelMetrics.maxListHeight(visibleRows: listSettings.maxVisibleRows)
        // Read live: the strip and the saved-view editor change outside the publishers above
        // (`pagesSubscription` re-applies after they do).
        let height = AgentPanelMetrics.height(
            for: presentation, maxListHeight: maxListHeight, isPeeking: isPeeking,
            isAnswering: isAnswering || model.pages.editor != nil,
            isComposing: isComposing, searchFieldLineCount: searchFieldLineCount, showsRoutingRow: showsRoutingRow,
            showsPageStrip: !isComposing && model.showsPageStrip,
            fitsContent: listSettings.fitsContent && !resizesVertically,
            commandRowCount: model.commandRows.count,
            isDetail: AgentPanelChrome.isDetail(isCardOpen: isCardOpen, isPeeking: isPeeking, isEditingView: model.pages.editor != nil),
            width: model.panelWidth
        )
        guard setsFrame else { return height }
        let size = CGSize(width: model.panelWidth, height: height)
        resizeContainer?.handles = resizeAnchor(placement: listSettings.placement).handles
        panel.setFrame(frame(for: size, listSettings: listSettings), display: panel.isVisible, animate: false)
        return height
    }

    /// The panel's frame: the Placement setting, except when opened from a hover spot other than the
    /// default bottom-right corner (then the shared frame hugging that spot).
    private func frame(for size: CGSize, listSettings: AgentListSettings) -> CGRect {
        if let spot = drawnAtSpot, let zone = cornerZone,
           let frame = EdgeRevealGeometry.panelFrame(for: spot, size: size, zone: zone, visibleFrame: placementFrame) {
            return frame
        }
        return AgentPanelPlacement.frame(size: size, in: placementFrame, placement: listSettings.placement)
    }

    /// The hover spot the panel is drawn at, when that is not the default corner (which keeps Placement).
    private var drawnAtSpot: EdgeRevealStyle? {
        guard let spot = openedFromSpot, spot != AgentBarSettings.defaultHoverSpot, cornerZone != nil else { return nil }
        return spot
    }

    private func startOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Global monitors only see clicks in other apps, i.e. outside the panel.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
    }

    /// Once AgentBar is the active app (a card text box is open), clicks in other apps no longer
    /// reach the global monitor above; the app losing the front is the signal instead. That
    /// dismisses the panel without handing focus back: the user chose the other app.
    private func startFocusObservers() {
        guard focusObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let resign = center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible, self.activation.isActive else { return }
                self.activation.appResignedActive()
                self.hide()
            }
        }
        let appeared = center.addObserver(forName: AnswerTextView.didAppearNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activation.textInputAppeared() }
        }
        // A genuine click into the search box (never its passive auto-focus) is the same
        // "dictation is about to type here" signal a card text box gives on appearing.
        let searchClicked = center.addObserver(forName: SearchFieldView.didReceiveClickNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activation.textInputAppeared() }
        }
        focusObservers = [resign, appeared, searchClicked]
    }

    private func stopFocusObservers() {
        focusObservers.forEach(NotificationCenter.default.removeObserver)
        focusObservers = []
    }

    private func stopOutsideClickMonitor() {
        guard let monitor = outsideClickMonitor else { return }
        NSEvent.removeMonitor(monitor)
        outsideClickMonitor = nil
    }

    private static func makePanel() -> CommandBarPanel {
        let panel = CommandBarPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "AgentBar"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.configureCommandBarOverlayBehavior()
        return panel
    }
}
