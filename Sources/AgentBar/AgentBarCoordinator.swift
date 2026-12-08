import IndieAgentSessions
import IndieCommandBar
import AppKit
import IndieHangLog
import Combine

/// Wires AgentBar together: status feed -> panel model, hotkeys -> cycle
/// controller -> panel, activation -> switch, and Settings -> all of them
/// (every setting applies live). Owned by the app delegate.
@MainActor
final class AgentBarCoordinator {
    private let settings = AgentBarSettings()
    private var statusSource: DashboardStatusSource
    private let model: AgentPanelModel
    private let panelController: AgentPanelController
    private let hotkeys = AgentHotkeys()
    private let modifierWatcher: ModifierReleaseWatcher
    private let cycleController: AgentCycleController
    /// A real mouse move inside the panel ends a keyboard cycle (no switch on release).
    private let pointerTakeover: CommandBarPointerTakeoverMonitor
    private let switchCoordinator: AgentSwitchCoordinator
    private let cornerTab: CornerTabController
    private let arrivalSounds: ArrivalSoundController
    private let focusOverlay: FocusOverlayController
    private var feedTask: Task<Void, Never>?
    private var settingsSubscriptions: Set<AnyCancellable> = []

    private lazy var settingsWindow = SettingsWindowController { [unowned self] navigator in
        SettingsView(
            settings: settings,
            actions: AgentBarSettingsActions(
                changeHotkey: { [unowned self] requested in changeHotkey(to: requested) },
                setHotkeyRecording: { [unowned self] isRecording in setHotkeyRecording(isRecording) },
                changeFocusHotkey: { [unowned self] requested in changeFocusHotkey(to: requested) }
            ),
            connectionTester: DashboardConnectionTester(),
            navigator: navigator
        )
    }

    private lazy var menuBarItem = MenuBarItemController(handlers: .init(
        showPanel: { [unowned self] in showPanel() },
        showSettings: { [unowned self] in showSettings() }
    ))

    init() {
        let endpoint = DashboardEndpoint(baseURL: settings.dashboardBaseURL)
        let statusSource = DashboardStatusSource(endpoint: endpoint)
        self.statusSource = statusSource
        let model = AgentPanelModel(listSettings: settings.list, dashboardAddress: endpoint.displayAddress)
        self.model = model
        model.statusSource = statusSource
        model.personaSource = statusSource
        model.routingAPIKeyStore = KeychainRoutingAPIKeyStore()
        model.applyRouting(settings.routing)
        model.treeModel.editing = statusSource
        let settings = settings
        let textInputActivation = TextInputActivation(
            focus: SystemAppFocus(),
            isShortcutModifierHeld: {
                let held = settings.hotkey.modifiers.intersection(.deviceIndependentFlagsMask)
                return !NSEvent.modifierFlags.intersection(held).isEmpty
            }
        )
        let panelController = AgentPanelController(model: model, activation: textInputActivation)
        self.panelController = panelController

        let cycleController = AgentCycleController(
            shortcutModifiers: settings.hotkey.modifiers,
            actions: .init(
                isPanelVisible: { panelController.isVisible },
                openPanel: { panelController.show() },
                moveSelection: { [model] step in
                    model.moveSelection(by: step)
                    return model.selectedAgentID != nil
                },
                commitSelection: { [model] in model.activateSelected() }
            )
        )
        self.cycleController = cycleController
        modifierWatcher = ModifierReleaseWatcher { flags in cycleController.modifiersChanged(flags) }
        pointerTakeover = CommandBarPointerTakeoverMonitor(
            isPointerInside: { panelController.frame.contains($0) },
            onTakeover: { cycleController.pointerTookOver() }
        )
        panelController.shortcutModifiers = { settings.hotkey.modifiers }

        switchCoordinator = AgentSwitchCoordinator(
            model: model,
            statusSource: statusSource,
            panel: .init(
                hide: { panelController.hide(restoringFocus: false, isAgentSwitch: true) },   // the switch brings the agent's app forward
                show: { panelController.show() },
                isVisible: { panelController.isVisible }
            )
        )
        cornerTab = CornerTabController(
            isEnabled: settings.showsCornerTab,
            spot: settings.hoverSpot,
            panel: .init(
                open: { panelController.show(fromSpot: $0) },   // grows from the hover spot, closes on pointer leave
                summary: { [model] in model.needsYouSummary() }
            ),
            model: model,
            activation: textInputActivation
        )
        arrivalSounds = ArrivalSoundController(settings: { [settings] in settings.sounds })
        focusOverlay = FocusOverlayController(model: model, activation: textInputActivation)
        wire()
        observeSettings()
    }

    func start() {
        beginFeed(from: statusSource)
        menuBarItem.setVisible(settings.showsMenuBarIcon)
        panelController.show()
    }

    /// Launching the app again (e.g. `open AgentBar.app`) summons the panel;
    /// the fallback when the global shortcut could not be registered.
    func showPanel() {
        Breadcrumb.note("show panel")
        panelController.show()
    }

    /// `agentbar://session/<rowId>` (another app asking to show a session): the panel opens as on a
    /// summon, with that row selected so the user can answer, message or approve it.
    func openSessionLink(_ url: URL) {
        Breadcrumb.note("open session link")
        guard let sessionID = AgentSessionLink().sessionID(from: url) else { return }
        panelController.show()
        model.revealSession(id: sessionID)
    }

    func showSettings() {
        settingsWindow.show()
    }

    // MARK: - Wiring

    private func wire() {
        model.onActivate = { [switchCoordinator] agent in
            Task { await switchCoordinator.switchTo(agent) }
        }
        panelController.onOpenSettings = { [unowned self] in showSettings() }
        cornerTab.onOpenSettings = { [unowned self] in showSettings() }
        model.onNeedsYouArrival = { [cornerTab] content in cornerTab.arrived(content) }
        model.onNeedsYouReading = { [arrivalSounds, cornerTab] arrivals, needsYou in
            arrivalSounds.observe(arrivals: arrivals, needsYou: needsYou ?? [])
            // The pool also holds Finished rows (for the "done" sound); the corner counts Needs you only.
            cornerTab.needsYouChanged(needsYou?.filter { $0.section == .needsYou })
        }
        panelController.onVisibilityChange = { [modifierWatcher, cycleController, cornerTab, pointerTakeover] isVisible in
            cornerTab.panelVisibilityChanged(isVisible)
            if isVisible {
                modifierWatcher.start()
                pointerTakeover.start()
            } else {
                modifierWatcher.stop()
                pointerTakeover.stop()
                cycleController.panelClosed()
            }
        }
        hotkeys.onPressed = { [cycleController, focusOverlay] direction in
            // The panel and Focus mode share the answer cards: never both at once.
            if focusOverlay.isVisible { focusOverlay.hide(restoringFocus: false) }
            cycleController.hotkeyPressed(direction, currentModifiers: NSEvent.modifierFlags)
        }
        reportHotkeyIssue(hotkeys.register(settings.hotkey), for: settings.hotkey)
        wireFocusMode()
    }

    /// Settings edits reach the running app here. `dropFirst` skips the value
    /// each property already has at subscription time.
    private func observeSettings() {
        settings.$list
            .dropFirst()
            .sink { [model] list in model.apply(list) }
            .store(in: &settingsSubscriptions)
        settings.$showsMenuBarIcon
            .dropFirst()
            .sink { [weak self] shows in self?.menuBarItem.setVisible(shows) }
            .store(in: &settingsSubscriptions)
        settings.$showsCornerTab
            .dropFirst()
            .sink { [weak self] shows in self?.cornerTab.setEnabled(shows) }
            .store(in: &settingsSubscriptions)
        settings.$hoverSpot
            .dropFirst()
            .sink { [weak self] spot in self?.cornerTab.setSpot(spot) }
            .store(in: &settingsSubscriptions)
        settings.$dashboardBaseURL
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] url in self?.switchDashboard(to: url) }
            .store(in: &settingsSubscriptions)
        settings.$routing
            .dropFirst()
            .sink { [model] routing in model.applyRouting(routing) }
            .store(in: &settingsSubscriptions)
    }

    // MARK: - Status feed

    private func beginFeed(from source: DashboardStatusSource) {
        Task { await source.start() }
        feedTask = Task { @MainActor [model] in
            for await snapshot in source.updates {
                guard !Task.isCancelled else { return }
                model.receive(snapshot)
            }
        }
    }

    /// Stops the old feed completely, then starts one on the new address.
    private func switchDashboard(to baseURL: URL) {
        feedTask?.cancel()
        let previousSource = statusSource
        Task { await previousSource.stop() }

        let endpoint = DashboardEndpoint(baseURL: baseURL)
        let source = DashboardStatusSource(endpoint: endpoint)
        statusSource = source
        switchCoordinator.statusSource = source
        model.statusSource = source
        model.personaSource = source
        model.treeModel.editing = source
        model.useDashboard(address: endpoint.displayAddress)
        beginFeed(from: source)
    }

    // MARK: - Focus mode

    private func wireFocusMode() {
        model.onOpenFocus = { [unowned self] in openFocusMode() }
        hotkeys.onFocusPressed = { [unowned self] in toggleFocusMode() }
        focusOverlay.onGoTo = { [switchCoordinator] agent in await switchCoordinator.switchTo(agent, surfacesFailure: false) }
        focusOverlay.onVisibilityChange = { [cornerTab] isVisible in cornerTab.panelVisibilityChanged(isVisible) }
        _ = hotkeys.registerFocus(settings.focusHotkey)
    }

    /// Panel button / ⌘F / the Focus shortcut: the panel steps aside for the overlay.
    private func openFocusMode() {
        if panelController.isVisible { panelController.hide(restoringFocus: false) }
        focusOverlay.show()
    }

    private func toggleFocusMode() {
        Breadcrumb.note("toggle focus mode")
        if focusOverlay.isVisible { focusOverlay.hide() } else { openFocusMode() }
    }

    private func changeFocusHotkey(to requested: AgentHotkeyConfig) -> HotkeyChangeOutcome {
        let previous = settings.focusHotkey
        if let refused = FocusHotkey.resolveChange(previous: previous, requested: requested, summon: settings.hotkey) {
            return refused
        }
        let issue = hotkeys.registerFocus(requested)
        let outcome = HotkeyChangeOutcome.resolve(previous: previous, requested: requested, registrationIssue: issue)
        if case .reverted = outcome { _ = hotkeys.registerFocus(previous) }
        settings.commitFocusHotkey(outcome.active)
        return outcome
    }

    // MARK: - Hotkey

    /// Registers `requested`; if macOS refuses it, puts the previous shortcut back.
    private func changeHotkey(to requested: AgentHotkeyConfig) -> HotkeyChangeOutcome {
        let previous = settings.hotkey
        if let clash = FocusHotkey.clashMessage(focus: settings.focusHotkey, summon: requested) {
            return .reverted(active: previous, message: "\(clash) Still using \(previous.displayName).")
        }
        let issue = hotkeys.register(requested)
        let outcome = HotkeyChangeOutcome.resolve(previous: previous, requested: requested, registrationIssue: issue)
        if case .reverted = outcome {
            reportHotkeyIssue(hotkeys.register(previous), for: previous)
        } else {
            reportHotkeyIssue(nil, for: requested)
        }
        settings.commitHotkey(outcome.active)
        cycleController.updateShortcutModifiers(outcome.active.modifiers)
        return outcome
    }

    /// While the recorder listens for keys, the global shortcut is off, so
    /// pressing it records it instead of triggering it.
    private func setHotkeyRecording(_ isRecording: Bool) {
        if isRecording {
            hotkeys.suspend()
        } else {
            reportHotkeyIssue(hotkeys.register(settings.hotkey), for: settings.hotkey)
            _ = hotkeys.registerFocus(settings.focusHotkey)
        }
    }

    private func reportHotkeyIssue(_ issue: String?, for config: AgentHotkeyConfig) {
        model.reportHotkeyIssue(issue.map { "\(config.displayName): \($0)" })
    }
}
