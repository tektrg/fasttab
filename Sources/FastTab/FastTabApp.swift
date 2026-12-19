import SwiftUI
import AppKit
import OSLog
import Combine
import IndieCommandBar
import IndieFeedbackUI
import IndieEdgeReveal
import IndieEdgeRevealUI
import IndieUpdate
import IndieHangLog

private let appLogger = Logger(subsystem: "app.theindie.FastTab", category: "AppDelegate")
let fastTabPresentLicenseActivationNotification = Notification.Name("FastTabPresentLicenseActivation")

/// How the bar was opened. Both list every tab; they differ only in the hover grace
/// period (`armShortcutOpenGracePeriod`) and, for hover reveals, the hover default view.
public enum CommandBarOpenTrigger: Sendable, Equatable {
    case shortcut
    case mouse
}

@MainActor
class AppState: ObservableObject {
    /// The shared bar's open/selection state (IndieCommandBar). `isVisible`
    /// and `selectedIndex` read and write it; its changes republish here.
    let commandBar = CommandBarController()
    private var commandBarForwarding: AnyCancellable?

    var isVisible: Bool {
        get { commandBar.isOpen }
        set {
            guard newValue != commandBar.isOpen else {
                commandBar.isOpen = newValue
                return
            }
            commandBar.isOpen = newValue
            // The outside-click dismiss monitor is a *global* event monitor: it
            // wakes this process for every mouse-down anywhere on the Mac. Only
            // keep it installed while the bar is actually visible, otherwise a
            // hidden background app burns energy (and fires a publish storm) on
            // every click the user makes in any other app.
            if newValue {
                CommandBarPanelController.shared.startOutsideClickMonitoring()
                CommandBarPanelController.shared.startHoverDismissMonitoring()
                CommandBarPanelController.shared.startPointerTakeoverMonitoring()
            } else {
                CommandBarPanelController.shared.stopOutsideClickMonitoring()
                CommandBarPanelController.shared.stopHoverDismissMonitoring()
                CommandBarPanelController.shared.stopPointerTakeoverMonitoring()
            }
        }
    }
    /// Mirrors `ContentView`'s search field so the hover-dismiss monitor (an
    /// AppKit service with no view access) can gate on it — see
    /// `CommandBarPanelController.evaluateHoverDismiss`.
    @Published var isSearchTextEmpty: Bool = true {
        didSet {
            guard isSearchTextEmpty != oldValue, isVisible else { return }
            CommandBarPanelController.shared.evaluateHoverDismiss()
        }
    }
    var selectedIndex: Int {
        get { commandBar.selectedIndex }
        set { commandBar.selectedIndex = newValue }
    }
    /// Where the error notice is drawn (window coordinates), nil when none: it hangs outside the
    /// bar, so clicks and the pointer over it must not close the bar.
    var errorNoticeFrameInWindow: CGRect?
    @Published var isRecordingShortcut: Bool = false
    @Published var wasOpenedByHover: Bool = false
    @Published var pendingInitialView: CommandBarView? = nil
    /// Demo mode only: the screen to show on the next command-bar open (`MacDemoScreen`).
    @Published var pendingDemoScreen: MacDemoScreen? = nil
    @Published var globalShortcutRegistrationIssue: String?
    let browserService = BrowserTabService()
    /// Hold-modifier-and-tap cycling; the hotkey handler advances it, ContentView commits it.
    /// A real mouse move inside the bar ends it (`pointerTookOver`).
    let cycleSession = AppState.makeCycleSession(store: .shared)

    /// Releasing any configured shortcut's modifier commits the cycled row.
    static func makeCycleSession(store: ShortcutStore) -> CycleSession {
        CycleSession(isShortcutModifierHeld: { flags in store.isAnyShortcutModifierHeld(in: flags) })
    }

    /// Mouse vs keyboard control of the highlighted row (`FastTabPointerSelection`).
    private var pointerSelection = FastTabPointerSelection()
    /// Published mirror of `pointerSelection.pointerHasControl`: while the mouse drives the
    /// selection the list doesn't scroll to follow it (that would slide rows under the pointer).
    @Published private(set) var pointerHasControl = false
    /// Set by `ContentView`: a listed row's id → its selection index (nil = not listed).
    var indexOfDisplayedRow: (String) -> Int? = { _ in nil }

    /// A real mouse move inside the bar (`CommandBarPointerTakeoverMonitor`): ends a keyboard cycle
    /// (releasing the modifier no longer opens the highlighted row) and gives the mouse the
    /// selection — the row under the pointer becomes the highlighted one.
    func pointerTookOver() {
        cycleSession.pointerTookOver()
        let index = pointerSelection.pointerMoved(selectedIndex: selectedIndex, indexOfRow: indexOfDisplayedRow)
        syncPointerHasControl()
        if let index { selectedIndex = index }
    }

    /// The pointer entered or left a listed row; while the mouse has control, entering selects it.
    func pointerHoverChanged(rowID: String, index: Int, isHovering: Bool) {
        if let next = pointerSelection.rowHoverChanged(rowID, index: index, isHovering: isHovering, selectedIndex: selectedIndex) {
            selectedIndex = next
        }
    }

    /// A key press or shortcut tap: the keyboard drives the highlight again.
    func keyboardTookControl() {
        pointerSelection.keyboardTookControl()
        syncPointerHasControl()
    }

    private func resetPointerSelection() {
        pointerSelection = FastTabPointerSelection()
        syncPointerHasControl()
    }

    private func syncPointerHasControl() {
        if pointerHasControl != pointerSelection.pointerHasControl {
            pointerHasControl = pointerSelection.pointerHasControl
        }
    }

    func recordTypingActivity() {
        CommandBarPanelController.shared.recordTypingActivity()
    }

    func resetTypingActivity() {
        CommandBarPanelController.shared.resetTypingActivity()
    }

    static let shared = AppState()
    private var cancellables = Set<AnyCancellable>()
    private weak var commandWindow: NSWindow?
    private var didHideInitialWindow = false
    private var pendingShowAfterAttach = false
    private var pendingLicenseActivationPresentation = false
    private var pendingOpenTrigger: CommandBarOpenTrigger = .mouse
    private var pendingRevealStyle: EdgeRevealStyle?

    init() {
        // Synchronous, like the @Published properties these replaced.
        commandBarForwarding = commandBar.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }

        browserService.objectWillChange
            .debounce(for: .milliseconds(16), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        SentLinkInbox.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.browserService.refetchCurrent()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        // FastTab List edits (here or synced from the phone) show in an open search.
        FastTabListStore.shared.$items
            .dropFirst()
            .removeDuplicates()
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.browserService.refetchCurrent() }
            .store(in: &cancellables)

        browserService.prewarmCaches()
        MyOrderStore.shared.bindToService(
            closer: { [weak self] result in self?.browserService.remove(result) },
            activator: { [weak self] result in self?.browserService.activate(result) },
            reopener: { [weak self] result in self?.browserService.openViaWebAppRoutingOrNormally(result) },
            otherBrowserOpener: { [weak self] result, targetBrowser in
                self?.browserService.openInBrowser(result, targetBrowserName: targetBrowser)
            },
            canceller: { [weak self] browser, url in self?.browserService.cancelRecentlyClosedTombstone(browserName: browser, url: url) },
            tabOrderSyncer: { SyncService.shared.updateTabOrder($0) },
            pinner: { [weak self] result, pinned in self?.browserService.togglePin(result, pinned: pinned) }
        )
        SyncService.shared.start()
    }

    func attachCommandWindow(_ window: NSWindow) {
        commandWindow = window

        if !didHideInitialWindow {
            didHideInitialWindow = true
            if !pendingShowAfterAttach {
                window.orderOut(nil)
                isVisible = false
            }
        }

        if pendingShowAfterAttach {
            pendingShowAfterAttach = false
            showCommandBar(
                revealStyle: pendingRevealStyle,
                initialView: pendingInitialView,
                openedBy: pendingOpenTrigger
            )
            pendingRevealStyle = nil
        }
    }

    var hasCommandWindow: Bool { commandWindow != nil }

    var isCommandWindowFrontAndActive: Bool {
        guard let commandWindow else { return false }
        return commandWindow.isVisible && commandWindow.isKeyWindow
    }

    /// Padding that keeps a floating bar inside its display's usable area (clear of the
    /// menu bar and Dock), from the canvas window the bar is drawn in.
    func commandBarFloatingPadding() -> EdgeInsets {
        guard let commandWindow, let screen = commandWindow.screen ?? NSScreen.main else {
            let m = CommandBarLayout.floatingMargin
            return EdgeInsets(top: m, leading: m, bottom: m, trailing: m)
        }
        return CommandBarLayout.floatingPadding(canvasFrame: commandWindow.frame, visibleFrame: screen.visibleFrame)
    }

    /// SwiftUI offset that moves the card from its anchored spot to where the pointer puts it
    /// (hover edges slide along the edge; "Follow the mouse" centres on the pointer).
    func commandBarPointerOffset(position: CommandBarResolvedPosition, pointer: CGPoint?, surfaceSize: CGSize) -> CGSize {
        guard position.followsMouse, let commandWindow else { return .zero }
        return CommandBarLayout.pointerOffset(
            position: position, pointer: pointer, surfaceSize: surfaceSize,
            canvasFrame: commandWindow.frame, screen: commandWindow.screen ?? NSScreen.main
        )
    }

    var commandWindowDebugState: String {
        guard let commandWindow else { return "window=nil" }
        return "visible=\(commandWindow.isVisible) key=\(commandWindow.isKeyWindow) main=\(commandWindow.isMainWindow) appActive=\(NSApp.isActive)"
    }

    func syncVisibilityFromCommandWindow() {
        let next = commandWindow?.isVisible ?? false
        // @Published republishes even on same-value assignment, so guard to
        // avoid redundant SwiftUI invalidations on every window key/resign.
        if next != isVisible { isVisible = next }
    }

    /// - Parameter revealStyle: non-nil when this open was triggered by the
    ///   notch/edge hover reveal (`EdgeRevealCoordinator`), rather than the
    ///   keyboard shortcut or menu-bar icon. Plays a brief grow-from-that-side
    ///   animation instead of appearing instantly.
    /// - Parameter openedBy: Whether triggered via keyboard shortcut or mouse
    ///   (hover, menu bar click, dock icon). Both list every tab; a shortcut open
    ///   also arms the hover-dismiss grace period.
    func showCommandBar(
        revealStyle: EdgeRevealStyle? = nil,
        initialView: CommandBarView? = nil,
        openedBy: CommandBarOpenTrigger = .mouse
    ) {
        pendingInitialView = initialView
        pendingRevealStyle = revealStyle
        pendingOpenTrigger = openedBy
        // Refreshes the card does not need to draw. A hover open runs them after the grow has landed:
        // they touch disk, iCloud and preferences on the main thread and froze the open.
        let refreshOnOpen = {
            LicenseService.shared.refreshTimeSensitiveState()
            SyncService.shared.fetchLatestChanges()
            SentLinkInbox.shared.reloadFromDisk()
        }
        if revealStyle != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { refreshOnOpen() }
        } else {
            refreshOnOpen()
        }

        guard let commandWindow else {
            pendingShowAfterAttach = true
            CommandBarPanelController.shared.prepare()

            if commandWindow == nil {
                appLogger.error("showCommandBar: commandWindow is nil and no opener available")
            }
            return
        }

        selectedIndex = -1
        // Each open starts keyboard-driven: a row under the resting pointer doesn't steal the
        // selection until the mouse really moves.
        resetPointerSelection()
        browserService.updateCurrentFlowSourceApp(bundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        commandWindow.configureCommandBarOverlayBehavior()
        // How this open was triggered + where the pointer is: the one input the card places itself from.
        CommandBarOpenSession.shared.begin(revealStyle: revealStyle)
        commandWindow.fitCommandBarCanvasToVisibleScreen(preferMouseScreen: true)

        // Keyboard / menu-bar opens: the pointer rests anywhere, so closing on leave waits for it to
        // have been on the bar first. Before ordering front: the monitor starts with the window.
        if FastTabPointerLeaveGates.requiresPointerVisit(isHoverReveal: revealStyle != nil) {
            CommandBarPanelController.shared.requirePointerVisitBeforeLeaveClose()
        }

        // Arm the grow animation before the window is ordered front: it must
        // already be in its shrunk presentation state for the first rendered
        // frame, or the bar flashes at full size for a frame before shrinking.
        let edge = edgeRevealGeometry(in: commandWindow)
        if revealStyle != nil, let edge {
            wasOpenedByHover = true
            CommandBarPanelController.shared.playRevealAnimation()
            CommandBarRevealProgress.shared.growFromEdge(view: edge.view, pivot: edge.pivot,
                                                         sliver: edge.sliver, sideways: edge.sideways)
        } else {
            wasOpenedByHover = revealStyle != nil
            if revealStyle != nil { CommandBarPanelController.shared.playRevealAnimation() }
            if edge == nil {
                CommandBarRevealProgress.shared.fadeIn()   // a floating card has no edge to grow from
            } else {
                CommandBarRevealProgress.shared.snapFull(edge: edge.map { ($0.view, $0.pivot, $0.sliver) })
            }
            if openedBy == .shortcut {
                CommandBarPanelController.shared.armShortcutOpenGracePeriod()
            }
        }

        commandWindow.orderFrontRegardless()
        commandWindow.makeKey()
        isVisible = commandWindow.isVisible
        presentPendingLicenseActivationIfNeeded()
    }

    /// Where an edge/notch card grows from and collapses into, for the window-server motion
    /// (`EdgeRevealLayerMotion`). Nil for a floating card. Read after the canvas is fitted.
    private func edgeRevealGeometry(in window: NSWindow)
        -> (view: NSView, pivot: CGPoint, sliver: CGSize, sideways: Bool)? {
        let position = CommandBarOpenSession.shared.position
        let anchor = position.anchor
        guard !anchor.isFloating, let view = window.contentView else { return nil }
        let surfaceSize = CommandBarRevealProgress.shared.surfaceSize
        // The card sits flush in the canvas at its hugged edge, slid by the pointer offset
        // (`ContentView` places it the same way), so this is the point its edge-anchor lands on.
        let pivot = EdgeRevealLayerMotion.pivot(
            unit: CommandBarLayout.revealAnchorUnitPoint(for: anchor), canvas: view.bounds.size,
            offset: commandBarPointerOffset(position: position, pointer: CommandBarOpenSession.shared.pointer,
                                            surfaceSize: surfaceSize)
        )
        let sideways = CommandBarLayout.isCompact(anchor)
        let landmarkSliver = CommandBarLayout.revealInitialScale(for: anchor, surfaceSize: surfaceSize)
        // Only a physical notch hides the sliver; anywhere else a sliver is a visible mini panel that
        // popped in before the grow and lingered after the collapse, so it starts/ends flat instead.
        let hiddenByNotch = anchor == .notch && CommandBarLayout.notchClearanceScreen != nil
        let sliver = hiddenByNotch ? landmarkSliver
            : EdgeRevealLayerMotion.vanished(landmarkSliver, depthIsHorizontal: sideways)
        return (view, pivot, sliver, sideways)
    }

    func hideCommandBar() {
        guard isVisible || (commandWindow?.isVisible ?? false) else { return }
        // Keep the window on screen for the shrink; `finishHidingAfterDismissAnimation()` orders it
        // out once that finishes. Started here, not from a SwiftUI `onChange`: that waited behind
        // the card's own update passes (same lag the open had).
        CommandBarRevealProgress.shared.close { [self] in finishHidingAfterDismissAnimation() }
    }

    /// Called once the shrink-out animation completes.
    func finishHidingAfterDismissAnimation() {
        commandWindow?.orderOut(nil)
        isVisible = false
        wasOpenedByHover = false
        pendingInitialView = nil
        pendingRevealStyle = nil
        pendingOpenTrigger = .mouse
    }

    func toggleCommandBar(openedBy: CommandBarOpenTrigger = .mouse) {
        if isVisible {
            hideCommandBar()
        } else {
            showCommandBar(openedBy: openedBy)
        }
    }

    func requestLicenseActivationPresentation() {
        pendingLicenseActivationPresentation = true
        showCommandBar(openedBy: .mouse)
    }

    private func presentPendingLicenseActivationIfNeeded() {
        guard pendingLicenseActivationPresentation else { return }
        pendingLicenseActivationPresentation = false
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: fastTabPresentLicenseActivationNotification,
                object: nil
            )
        }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private let hotkeyService = GlobalHotkeyService(
        signature: GlobalHotkeyService.fourCharCode("CBAR"),
        logSubsystem: "app.theindie.FastTab",
        logCategory: "GlobalHotkey"
    )
    private var cancellables = Set<AnyCancellable>()
    /// Read at init, before the tab poll writes recency data (`FastTabTelemetry.isExistingUser`).
    private let telemetryIsExistingUser = FastTabTelemetry.isExistingUser(defaults: .standard)

    func applicationDidFinishLaunching(_ notification: Notification) {
        appLogger.info("Application did finish launching")
        // Freeze log: main-thread stalls >250 ms → ~/Library/Logs/FastTab/hangs.log with the last actions.
        HangWatchdog.start(logURL: HangWatchdog.defaultLogURL(app: "FastTab"))
        Breadcrumb.note("launch")
        FastTabTelemetry.start(isExistingUser: telemetryIsExistingUser, license: LicenseService.shared)
        NSApp.setActivationPolicy(.accessory)
        // No idle-sleep-disable / App-Nap-exemption activity token here: the
        // notch/edge hover trigger (`EdgeRevealCoordinator`) is invisible
        // `NSTrackingArea` windows, not a continuous global mouse monitor, so
        // detection is delivered on demand by the window server instead of
        // depending on this process staying unthrottled in the background.
        CommandBarPanelController.shared.prepare()
        setupGlobalShortcut()
        EdgeRevealCoordinator.shared.start()
        ExtensionBridge.shared.start()
        NativeHostInstaller.shared.installIfNeeded()
        LicenseService.shared.validateForLaunch()
        registerForCloudKitPushes()
        if !MacDemoMode.isEnabled { FastTabFeedback.start() }  // demo: no keychain prompt, no network
        WebReaderController.shared.start()

        #if DEBUG
        // Screenshot/QA hook: open the reader on a URL at launch (debug builds only).
        if let readerURL = ProcessInfo.processInfo.environment["FASTTAB_OPEN_READER_URL"] {
            MacReaderWindowRouter.shared.open(url: readerURL, title: nil)
        }
        #endif

        if CommandLine.arguments.contains("--cloudkit-spike") {
            CloudKitSpike.run()
        }

        // Consumed on every launch (even when onboarding shows) so the one-shot
        // flag never lingers into a later launch.
        let openBarAfterRelaunch = consumeOpenCommandBarAfterRelaunchRequest()
        if let demoScreen = MacDemoScreen.atLaunch {
            // Demo screenshots: skip onboarding, open the requested screen (ContentView applies it).
            // SwiftUI may open the Settings window at launch, which takes focus and closes the bar:
            // close it for bar screens, and open the bar again if it did close.
            func openDemoScreen() {
                if demoScreen.settingsTab == nil {
                    for window in NSApp.windows where window.identifier?.rawValue.contains("Settings") == true {
                        window.close()
                    }
                }
                AppState.shared.pendingDemoScreen = demoScreen
                AppState.shared.showCommandBar(revealStyle: demoScreen.revealStyle, openedBy: .mouse)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { openDemoScreen() }
            // The reader screen hides the bar on purpose: don't reopen it.
            if demoScreen.settingsTab == nil, demoScreen != .reader {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    if !AppState.shared.isVisible { openDemoScreen() }
                }
            }
        } else if OnboardingWindowController.shared.isNeeded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                OnboardingWindowController.shared.show()
            }
        } else if openBarAfterRelaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                AppState.shared.showCommandBar(openedBy: .mouse)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard !MacDemoMode.isEnabled else { return }
            UpdateService.shared.checkForUpdates(manual: false)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            LicenseService.shared.handleActivationURL(url)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.browserService.flushPendingPersistence()
        MyOrderStore.shared.flush()
        FastTabListStore.shared.flushPendingWrite()
        CustomViewSemanticCache.sharedIfLoaded?.flush()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppState.shared.showCommandBar(openedBy: .mouse)
        return true
    }

    // MARK: - CloudKit Push

    /// `CKSyncEngine` already registers the CloudKit-side subscription, so
    /// CloudKit is sending pushes whether or not we ask for them. This is the
    /// only thing standing between those pushes and the app: an unregistered
    /// process just never sees them.
    ///
    /// No `UNUserNotificationCenter` authorization request, deliberately —
    /// these are silent data pushes that never surface a banner, so asking would
    /// put a permission alert in front of the user for nothing.
    private func registerForCloudKitPushes() {
        guard !MacDemoMode.isEnabled else { return }
        NSApplication.shared.registerForRemoteNotifications()
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        appLogger.info("Registered for CloudKit pushes (token \(deviceToken.count) bytes)")
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Almost always provisioning: the App ID or the signing profile does not
        // carry the Push Notifications capability. Sync still works on its poll,
        // just not instantly — so this is loud in the log and silent in the UI.
        appLogger.error("CloudKit push registration failed: \(error.localizedDescription, privacy: .public)")
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        SyncService.shared.handleRemoteNotification(userInfo)
    }

    private func setupGlobalShortcut() {
        let store = ShortcutStore.shared

        hotkeyService.onHotKeyPressed = { [weak self] hotkeyID in
            Task { @MainActor in
                self?.handleGlobalShortcut(id: hotkeyID)
            }
        }

        applyAllShortcuts()

        Publishers.CombineLatest4(store.$keyCode, store.$modifiers, store.$recentsShortcut, store.$stackShortcut)
            .sink { [weak self] _ in
                self?.applyAllShortcuts()
            }
            .store(in: &cancellables)

        appLogger.info("Global hotkey service registered shortcuts")
    }

    private func applyAllShortcuts() {
        let store = ShortcutStore.shared

        // ID 1: Primary shortcut
        let result = hotkeyService.registerShortcut(id: 1, keyCode: store.keyCode, modifiers: store.modifiers)
        let issue = result.userMessage(appName: "FastTab")
        AppState.shared.globalShortcutRegistrationIssue = issue
        if let message = issue {
            appLogger.error("Primary global hotkey registration issue: \(message, privacy: .public)")
        }

        // ID 2: Recents
        if let recents = store.recentsShortcut {
            hotkeyService.registerShortcut(id: 2, keyCode: recents.keyCode, modifiers: recents.modifierFlags)
        } else {
            hotkeyService.unregisterShortcut(id: 2)
        }

        // ID 3: Stack
        if let stack = store.stackShortcut {
            hotkeyService.registerShortcut(id: 3, keyCode: stack.keyCode, modifiers: stack.modifierFlags)
        } else {
            hotkeyService.unregisterShortcut(id: 3)
        }
    }

    private func advanceCycle() {
        let appState = AppState.shared
        guard appState.isVisible else { return }
        appState.cycleSession.advance()
    }

    private func handleGlobalShortcut(id: UInt32) {
        let appState = AppState.shared
        let viewStore = CommandBarViewStore.shared

        switch id {
        case 1:
            let shouldCycle = appState.isCommandWindowFrontAndActive
            if shouldCycle {
                advanceCycle()
            } else {
                appState.showCommandBar(openedBy: .shortcut)
            }
        case 2:
            if appState.isCommandWindowFrontAndActive && viewStore.activeView == .recents {
                advanceCycle()
            } else {
                viewStore.selectView(.recents)
                if !appState.isVisible {
                    appState.showCommandBar(initialView: .recents, openedBy: .shortcut)
                }
            }
        case 3:
            if appState.isCommandWindowFrontAndActive && viewStore.activeView == .stack {
                advanceCycle()
            } else {
                viewStore.selectView(.stack)
                if !appState.isVisible {
                    appState.showCommandBar(initialView: .stack, openedBy: .shortcut)
                }
            }
        default:
            break
        }
    }
}

@main
struct FastTabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var appState = AppState.shared
    @StateObject private var updateService = UpdateService.shared
    @StateObject private var licenseService = LicenseService.shared
    @StateObject private var syncService = SyncService.shared
    /// Persisted preference, read/written from Settings.
    @AppStorage(CommandBarAppearance.menuBarIconVisibleKey) private var menuBarIconPreference: Bool = true
    /// What `MenuBarExtra(isInserted:)` actually binds to. Deliberately a
    /// plain `@State`, not the `@AppStorage` above: SwiftUI's internal
    /// `MenuBarExtraController` observes `isInserted` via KVO, and wiring
    /// that directly to `@AppStorage`'s NSUserDefaultsController-backed
    /// storage sends the controller into a self-triggering write/observe
    /// loop (it writes the binding, which notifies itself, which writes
    /// again) that pegs the main thread at ~100% CPU forever. `@State`'s
    /// storage isn't KVO/UserDefaults-based, so the controller can't
    /// re-trigger itself through it — the two `onChange`s below just keep
    /// this mirror in sync with the persisted preference by hand.
    @State private var menuBarIconInserted: Bool = true

    init() {
        // Before any store loads: demo mode swaps in made-up data (`MacDemoMode`).
        MacDemoMode.prepare()
    }

    var body: some Scene {
        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(licenseService)
        }
        .windowToolbarStyle(.unifiedCompact)

        // The glyph is intentionally constant. Sync health is reported in the
        // menu's status line and in Settings, never as a badge on the icon:
        // sync starts unconditionally at launch, so a Mac-only user who never
        // signs into iCloud would wear a permanent, undismissable warning.
        MenuBarExtra(isInserted: $menuBarIconInserted) {
            menuBarContent
        } label: {
            // Red dot on the icon while the creator has something new (reply or release note).
            FeedbackNewsIconLabel(symbolName: "command", center: FastTabFeedback.center)
        }
        .menuBarExtraStyle(.menu)
        .onChange(of: menuBarIconPreference, initial: true) { _, newValue in
            if menuBarIconInserted != newValue { menuBarIconInserted = newValue }
        }
        .onChange(of: menuBarIconInserted) { _, newValue in
            if menuBarIconPreference != newValue { menuBarIconPreference = newValue }
        }
    }

    /// Live sync state, and the way into the Sync section of Settings. Replaces
    /// the old "Test CloudKit Sync…" developer probe, which wrote to a log file
    /// and told the user nothing.
    @ViewBuilder
    private var syncStatusMenuItem: some View {
        let statusLine = SyncStatusPresentation.menuStatusLine(
            health: syncService.syncHealth,
            lastSuccessfulSyncAt: syncService.lastSuccessfulSyncAt
        )

        MenuBarSettingsButton(tab: .sync) {
            if syncService.syncHealth.isBlocked {
                Label(statusLine, systemImage: "exclamationmark.icloud.fill")
            } else {
                Text(statusLine)
            }
        }
    }

    @ViewBuilder
    private var menuBarContent: some View {
        Button(appState.isVisible ? "Hide FastTab" : "Show FastTab") {
            appState.toggleCommandBar(openedBy: .mouse)
        }

        syncStatusMenuItem

        Divider()

        Button("Buy FastTab…") {
            licenseService.openCheckout(source: .menuBar)
        }

        Button("Enter License Key…") {
            appState.requestLicenseActivationPresentation()
        }

        Button("Manage License…") {
            licenseService.openManageLicense()
        }

        Divider()

        MenuBarSettingsButton {
            Text("Settings…")
        }
        .keyboardShortcut(",", modifiers: .command)

        Button(OnboardingWindowController.replayMenuTitle) {
            OnboardingWindowController.shared.show()
        }

        Button {
            FastTabFeedback.chatWindow.show()
        } label: {
            Label {
                Text(FastTabFeedback.menuTitle + "…")
            } icon: {
                Image(nsImage: FeedbackNewsIcon.menuItemImage(symbolName: FastTabFeedback.symbolName, hasNews: FastTabFeedback.center.hasNews))
            }
        }

        Button("Feedback & Support…") {
            licenseService.openSupport()
        }

        Divider()

        Button("Check for Updates…") {
            updateService.checkForUpdates(manual: true)
        }

        switch updateService.status {
        case .available(let version, _):
            Button("Update to v\(version)") {
                updateService.performPrimaryAction()
            }
        case .readyToRestart(let version):
            Button("Restart to Update v\(version)") {
                updateService.performPrimaryAction()
            }
        default:
            EmptyView()
        }

        Button("Quit") {
            NSApp.terminate(nil)
        }
    }
}

/// Opens Settings from `MenuBarExtra` via `SettingsWindowTracker` so the window
/// activates and comes to the front (plain `SettingsLink` opens buried in an `.accessory` app).
private struct MenuBarSettingsButton<Label: View>: View {
    var tab: SettingsTab? = nil
    @ViewBuilder var label: () -> Label
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            SettingsWindowTracker.shared.open(tab, using: openSettings)
        } label: {
            label()
        }
    }
}

@MainActor
private final class CommandBarPanelController: NSObject {
    static let shared = CommandBarPanelController()

    private var panel: CommandBarPanel?
    private weak var observedWindow: NSWindow?
    private var globalMouseDownMonitor: Any?
    /// Closes the bar when the pointer leaves it while the search box is empty (shared rule:
    /// `CommandBarPointerLeaveMonitor`). Open menus are ignored here, as before the move.
    private lazy var pointerLeaveMonitor = CommandBarPointerLeaveMonitor(hooks: .init(
        isSearchEmpty: { AppState.shared.isSearchTextEmpty },
        isHeld: { [weak self] in
            FastTabPointerLeaveGates.isHeld(
                isFloating: CommandBarOpenSession.shared.position.anchor.isFloating, isVisible: AppState.shared.isVisible,
                editorHoldsBar: CustomViewEditorPresenter.shared.holdsBar, hasPanel: self?.panel != nil
            )
        },
        isPointerOutside: { [weak self] location in self?.isCursorOutsideSurface(location) ?? true },
        close: { AppState.shared.hideCommandBar() },
        holdsWhileMenuOpen: false,
        // A held shortcut modifier (keyboard cycle) holds the bar; the monitor reads the live
        // keyboard state, so a missed key-up can't leave the bar stuck open, and a release re-checks.
        isShortcutModifierHeld: { ShortcutStore.shared.isAnyShortcutModifierHeld(in: $0) }
    ))
    /// A real mouse move inside the bar takes control from the keyboard: it ends a keyboard cycle
    /// and the hovered row becomes the selection (shared `CommandBarPointerTakeoverMonitor`,
    /// `AppState.pointerTookOver`).
    private lazy var pointerTakeoverMonitor = CommandBarPointerTakeoverMonitor(
        isPointerInside: { [weak self] location in !(self?.isCursorOutsideSurface(location) ?? true) },
        onTakeover: { AppState.shared.pointerTookOver() }
    )

    func prepare() {
        _ = commandPanel
    }

    /// Called from `AppState.showCommandBar` for shortcut opens
    /// (not hover reveals) to start the grace window before hover-dismiss
    /// can arm (`FastTabPointerLeaveGates.shortcutOpenGrace`).
    func armShortcutOpenGracePeriod() {
        pointerLeaveMonitor.delayArming(until: Date().addingTimeInterval(FastTabPointerLeaveGates.shortcutOpenGrace))
    }

    /// Called from `AppState.showCommandBar` for every open except a hover reveal: no close on
    /// leave until the pointer has been on the bar (`FastTabPointerLeaveGates.requiresPointerVisit`).
    func requirePointerVisitBeforeLeaveClose() {
        pointerLeaveMonitor.requirePointerVisit()
    }

    func recordTypingActivity() {
        pointerLeaveMonitor.noteTyping(restartingPendingClose: true)
    }

    func resetTypingActivity() {
        pointerLeaveMonitor.resetTyping()
    }

    private var commandPanel: CommandBarPanel {
        if let panel { return panel }

        let rootView = ContentView(env: .live)
            .environmentObject(AppState.shared)
            .environmentObject(LicenseService.shared)

        let panel = CommandBarPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.shouldDismissClick = { [weak panel] screenLocation in
            guard let panel else { return false }
            if FastTabErrorNoticeHit.contains(
                screenLocation, noticeInWindow: AppState.shared.errorNoticeFrameInWindow, windowFrame: panel.frame
            ) { return false }
            return CommandBarLayout.shouldDismissClick(
                at: screenLocation,
                in: panel.frame,
                position: CommandBarOpenSession.shared.position,
                pointer: CommandBarOpenSession.shared.pointer,
                visibleFrame: panel.screen?.visibleFrame
            )
        }
        panel.onDismiss = { AppState.shared.hideCommandBar() }
        panel.identifier = NSUserInterfaceItemIdentifier("command-bar-panel")
        panel.title = "Command Bar"
        panel.contentViewController = NSHostingController(rootView: rootView)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        // AppKit plays its own appear animation for panels (a fade plus a ~2%
        // scale-up about the window's centre). This window is the size of the
        // whole screen, so that 2% is ~12pt of displacement at its edges: the
        // reveal's first frames were composited inset from the screen edge and
        // slid flush over ~0.12s, which read as a gap the bar grew out of. The
        // reveal is our own spring — AppKit must not animate the window at all.
        panel.animationBehavior = .none
        panel.configureCommandBarOverlayBehavior()
        panel.fitCommandBarCanvasToVisibleScreen(preferMouseScreen: true)

        installWindowObservers(for: panel)
        AppState.shared.attachCommandWindow(panel)
        AppState.shared.syncVisibilityFromCommandWindow()

        self.panel = panel
        return panel
    }

    private func installWindowObservers(for window: NSWindow) {
        guard observedWindow !== window else { return }

        observedWindow = window

        let center = NotificationCenter.default
        center.removeObserver(self)

        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification
        ]

        for name in names {
            center.addObserver(
                self,
                selector: #selector(handleObservedWindowChange),
                name: name,
                object: window
            )
        }

        center.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    @objc private func handleObservedWindowChange() {
        AppState.shared.syncVisibilityFromCommandWindow()
    }

    @objc private func handleScreenParametersChanged() {
        guard let observedWindow, observedWindow.isVisible else { return }
        observedWindow.fitCommandBarCanvasToVisibleScreen(preferMouseScreen: false)
    }

    /// Arms the SwiftUI-native grow-from-edge reveal animation (see
    /// `CommandBarRevealTrigger`/`ContentView`) instead of the instant
    /// appearance used by the keyboard shortcut. Must run before the window
    /// is ordered front so the first rendered frame is already in its
    /// shrunk state, matching the same requirement the previous CALayer-based
    /// version had — a raw `CABasicAnimation` on the whole (screen-sized)
    /// content-view layer read as the bar sliding into place rather than
    /// expanding from the edge, since the anchor was applied to the entire
    /// canvas rather than just the visible surface within it.
    func playRevealAnimation() {
        CommandBarRevealTrigger.shared.fire()
    }

    func startOutsideClickMonitoring() {
        guard globalMouseDownMonitor == nil else { return }

        let eventMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) { _ in
            DispatchQueue.main.async {
                guard AppState.shared.isVisible else { return }
                AppState.shared.hideCommandBar()
            }
        }
    }

    func stopOutsideClickMonitoring() {
        guard let monitor = globalMouseDownMonitor else { return }
        NSEvent.removeMonitor(monitor)
        globalMouseDownMonitor = nil
    }

    /// Auto-collapses the bar when the cursor leaves it while the search field
    /// is empty — an idle, untouched bar shouldn't linger on screen. Gated on
    /// empty search so it never yanks the bar away mid-query.
    ///
    /// Needs both a global and a local mouse-moved monitor: the global monitor alone goes quiet while one
    /// of our own windows is frontmost, which is exactly when this needs to
    /// keep tracking the cursor leaving that window.
    func startHoverDismissMonitoring() {
        guard !pointerLeaveMonitor.isRunning else { return }
        // Brief open grace so minor pointer jitter while the hover reveal
        // spring is expanding never prematurely dismisses the bar; shortcut
        // opens extend this via `armShortcutOpenGracePeriod` before this runs.
        pointerLeaveMonitor.start(openGrace: 0.2)
    }

    func stopHoverDismissMonitoring() {
        pointerLeaveMonitor.stop()
    }

    func startPointerTakeoverMonitoring() {
        guard !pointerTakeoverMonitor.isRunning else { return }
        pointerTakeoverMonitor.start()
    }

    func stopPointerTakeoverMonitoring() {
        pointerTakeoverMonitor.stop()
    }

    /// Re-check now: called when the search box empties/fills, so it reacts
    /// to the search being cleared while the cursor is already outside.
    func evaluateHoverDismiss() {
        pointerLeaveMonitor.evaluate()
    }

    /// Off the bar as drawn (`FastTabPointerLeaveGates.isOutsideDrawnBar`), for the leave close,
    /// its has-visited check and the mouse takeover alike. A live search at a top position draws
    /// the short panel, so the empty screen below it is off the bar.
    private func isCursorOutsideSurface(_ location: CGPoint) -> Bool {
        guard let panel else { return true }
        return FastTabPointerLeaveGates.isOutsideDrawnBar(
            location,
            panelFrame: panel.frame,
            visibleFrame: panel.screen?.visibleFrame,
            position: CommandBarOpenSession.shared.position,
            pointer: CommandBarOpenSession.shared.pointer,
            view: CommandBarViewStore.shared.activeView,
            isSearching: !AppState.shared.isSearchTextEmpty,
            errorNoticeInWindow: AppState.shared.errorNoticeFrameInWindow
        )
    }
}

extension NSWindow {
    /// FastTab's canvas sizing for the kit's `fitCommandBarCanvasToVisibleScreen`.
    func fitCommandBarCanvasToVisibleScreen(preferMouseScreen: Bool) {
        fitCommandBarCanvasToVisibleScreen(
            preferMouseScreen: preferMouseScreen,
            canvasFrame: CommandBarLayout.canvasFrame(for:)
        )
    }
}
