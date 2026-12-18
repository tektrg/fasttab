import Foundation
import Combine
#if FOCUS_SCREEN_TIME
import FamilyControls
#endif
import IndieMetrics
import IndiePowerUps

/// App side of Focus reading: keeps the app-group store current (today's words, power-up, reader
/// open) and re-runs `FocusShield.reapply` on foreground, after each reading write and on settings
/// changes. Status itself is owned by `FocusGate`; this only feeds it and publishes the result.
@MainActor
final class FocusCoordinator: ObservableObject {
    static let shared = FocusCoordinator()

    /// Focus reading is left out of 1.0.0 (owner 2026-12-16): no Family Controls (Distribution)
    /// approval yet, so the app ships without the entitlement or the three Focus extensions.
    /// false = no More row, and the coordinator never touches Screen Time. See ios/project.yml.
    nonisolated static let isAvailable = false

    /// Where the paid check plugs in (every power-up is ungated until payments land).
    static var gate = PowerUpGate.allEnabled

    @Published private(set) var state: FocusStatus = .off
    @Published private(set) var wordsToday: Double = 0
    @Published private(set) var auth: FocusAuth = .notDetermined
    /// Today's record and the all-time temptation count as of the last re-check (read off main).
    @Published private(set) var record: FocusDayRecord?
    @Published private(set) var temptationsTotal = 0
    /// A failure the user should see (escape or session refused, Screen Time not responding).
    @Published var notice: String?

    let store: FocusStore
    private let effects: any FocusEffects
    private let events: AnyPublisher<[MetricEvent], Never>
    private var subscription: AnyCancellable?
    private var applyDebounce: Task<Void, Never>?
    private var seeding: Task<Void, Never>?
    private var tally = FocusWordTally()
    /// Events that landed while a seed scan ran: the scan may or may not include them, so seed again.
    private var landedDuringSeed = false

    init(
        store: FocusStore = FocusStore(),
        effects: any FocusEffects = LiveFocusEffects(),
        events: AnyPublisher<[MetricEvent], Never>? = nil
    ) {
        self.store = store
        self.effects = effects
        self.events = events ?? ReadingStatsRecorder.shared.eventsLanded.eraseToAnyPublisher()
    }

    var isPowerUpEnabled: Bool { Self.gate.isEnabled(.focusShield) }
#if FOCUS_SCREEN_TIME
    var selection: FamilyActivitySelection { FocusShield.selection(store) }
#endif
    var goalWords: Int { ReadingGoal.dailyWords(in: store.defaults) }
    /// Focus does any work at all only while this is true.
    var isActive: Bool { isPowerUpEnabled && store.switchedOn }
    /// Screen Time + file-lock work runs here, never on the main thread (UI never waits), one at a time.
    private static let queue = DispatchQueue(label: "app.theindie.FastTabMobile.focus", qos: .userInitiated)
    private var applyGeneration = 0

    /// Runs blocking Focus work on the serial Focus queue.
    private nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }

    /// At launch. Focus off: nothing at all, except one clean-up if a previous on-state may have left
    /// a shield or schedule behind. Focus on: follow reading writes and seed today's words.
    func start() {
        guard Self.isAvailable else { return }
        store.powerUpEnabled = isPowerUpEnabled
        guard isActive else {
            clearLeftoversIfNeeded()
            return
        }
        activate()
    }

    /// On foreground (new day, revoked permission). Does nothing while Focus is off.
    func refresh() {
        guard Self.isAvailable, isActive else { return }
        activate()
        if tally.needsSeed(FocusDay(Date(), calendar: .current)) { seed() } else { apply() }
    }

    private func activate() {
        store.shieldMayBeActive = true
        guard subscription == nil else { return }
        subscription = events.receive(on: RunLoop.main).sink { [weak self] in self?.landed($0) }
        seed()
    }

    private func deactivate() {
        subscription = nil
        applyDebounce?.cancel()
        seeding?.cancel()
        seeding = nil
        tally = FocusWordTally()
        clearLeftoversIfNeeded(force: true)
        state = .off
    }

    private func clearLeftoversIfNeeded(force: Bool = false) {
        guard force || store.shieldMayBeActive else { return }
        store.shieldMayBeActive = false
        let effects = effects
        Task { await Self.offMain { effects.clearAll() } }
    }

    /// New reading events: add today's words to the running total (no log read), then re-check soon.
    private func landed(_ events: [MetricEvent]) {
        guard isActive else { return }
        let calendar = Calendar.current, now = Date()
        if seeding != nil { landedDuringSeed = true; return }
        let entries = events.map { FocusReadingLog.Entry(timestamp: $0.timestamp, metric: $0.metric, value: $0.value) }
        guard tally.add(entries, now: now, calendar: calendar) else { seed(); return }
        publishWords(now: now, calendar: calendar)
        scheduleApply()
    }

    /// Today's words from the log, once per day (bounded backward scan, off main).
    private func seed() {
        guard seeding == nil else { return }
        let effects = effects
        seeding = Task {
            var total = 0.0, now = Date(), calendar = Calendar.current
            for _ in 0..<3 {
                landedDuringSeed = false
                now = Date(); calendar = .current
                let (n, c) = (now, calendar)
                total = await Self.offMain { effects.wordsToday(now: n, calendar: c) }
                if Task.isCancelled { return }
                if !landedDuringSeed { break }
            }
            tally.seed(FocusDay(now, calendar: calendar), words: total)
            seeding = nil
            publishWords(now: now, calendar: calendar)
            apply()
        }
    }

    private func publishWords(now: Date, calendar: Calendar) {
        wordsToday = tally.words
        store.saveWords(tally.words, day: FocusDay(now, calendar: calendar))
    }

    private func scheduleApply() {
        applyDebounce?.cancel()
        applyDebounce = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { apply() }
        }
    }

    /// Same rule the extensions use on the log file (`FocusReadingLog`).
    static func wordsToday(_ events: [MetricEvent], now: Date, calendar: Calendar) -> Double {
        FocusReadingLog.wordsToday(
            events.lazy.map { FocusReadingLog.Entry(timestamp: $0.timestamp, metric: $0.metric, value: $0.value) },
            now: now, calendar: calendar
        )
    }

    /// Re-evaluates off the main thread and shields/clears only if that changed; the newest call's
    /// result is published. Nothing while Focus is off. A lock timeout keeps the last state (logged).
    func apply() {
        guard Self.isAvailable else { return }
        store.powerUpEnabled = isPowerUpEnabled
        guard isActive else { return }
        auth = FocusShield.auth
        applyGeneration += 1
        let generation = applyGeneration, store = store, effects = effects
        Task {
            let (decision, total) = await Self.offMain { (effects.reapply(store), store.temptationsTotal) }
            guard generation == applyGeneration else { return }
            if let decision {
                state = decision.state
                record = decision.record
            }
            temptationsTotal = total
        }
    }

    // MARK: - Settings (More → Focus)

    func requestAuthorization() async {
#if FOCUS_SCREEN_TIME
        try? await AuthorizationCenter.shared.requestAuthorization(for: .individual)
#endif
        if FocusShield.auth == .approved, store.switchedOn { await startDailyMonitoring() }
        apply()
    }

    func setSwitchedOn(_ on: Bool) {
        store.switchedOn = on
        if on, isActive {
            activate()
            Task { await startDailyMonitoring() }
        } else if !on {
            store.sessionEndsAt = nil
            deactivate()  // the one clear: shield + every schedule
        }
    }

    private func startDailyMonitoring() async {
        let started = await Self.offMain { FocusShield.startDailyMonitoring() }
        guard !started else { return }
        notice = "Screen Time didn't accept the midnight re-check, so blocking may not restart tomorrow. Check Screen Time permission in Settings, then turn Focus off and on."
    }

#if FOCUS_SCREEN_TIME
    func setSelection(_ selection: FamilyActivitySelection) {
        store.selectionData = try? JSONEncoder().encode(selection)
        apply()
    }
#endif

    func setMode(_ mode: FocusMode) {
        store.mode = mode
        store.sessionEndsAt = nil
        apply()
    }

    /// Starts only if Screen Time accepts the end-of-session wake-up (else apps could stay blocked
    /// with the app closed); tells the user when it doesn't.
    func startSession(minutes: Int) {
        let now = Date(), end = now.addingTimeInterval(TimeInterval(minutes * 60))
        Task {
            let failure: String? = await Self.offMain {
                do { try FocusShield.startOneOff(FocusShield.sessionActivity, from: now, to: end); return nil } catch {
                    FocusShield.logger.error("Focus session not started: \(error.localizedDescription, privacy: .public)")
                    return error.localizedDescription
                }
            }
            if let failure {
                notice = "Couldn't start the session: Screen Time refused the timer (\(failure)). Check Screen Time permission in Settings."
                return
            }
            store.sessionEndsAt = end
            apply()
        }
    }

    func endSession() {
        store.sessionEndsAt = nil
        apply()
    }

    func useEscape() {
        let store = store
        Task {
            switch await Self.offMain({ FocusShield.useEscape(store) }) {
            case .granted: break
            case .notAllowed: notice = "No unblock available right now (2 a day, only while apps are blocked)."
            case .failed(let reason):
                notice = "Couldn't unblock: \(reason). Check Screen Time permission in Settings; apps stay blocked."
            }
            apply()
        }
    }

    // MARK: - Reader presence (while-reading mode)

    private var presence = ReaderPresence()

    func readerOpened() { updatePresence { $0.readerOpened() } }
    func readerClosed() { updatePresence { $0.readerClosed() } }
    /// Reader's scene went active or to the background (`.inactive` is ignored by the caller).
    func readerScene(active: Bool) { updatePresence { $0.scene(active: active) } }

    private var heartbeat: Timer?

    private func updatePresence(_ change: (inout ReaderPresence) -> Void) {
        guard Self.isAvailable else { return }
        change(&presence)
        guard store.readerOpen != presence.isReading else { return }
        store.readerOpen = presence.isReading
        if presence.isReading {
            beat()
            heartbeat = Timer.scheduledTimer(withTimeInterval: FocusGate.readerHeartbeatEvery, repeats: true) { _ in
                Task { @MainActor in FocusCoordinator.shared.beat() }
            }
        } else {
            heartbeat?.invalidate()
            heartbeat = nil
            store.readerHeartbeat = nil
            if isActive { Task { await Self.offMain { FocusShield.stopMonitoring(FocusShield.readerActivity) } } }
        }
        apply()
    }

    /// While the reader is open: "still here", and push the 15-min safety wake-up forward. If the
    /// app is killed, the wake-up fires, the monitor sees the stale beat and unshields (FocusGate).
    private func beat() {
        guard presence.isReading else { return }
        let now = Date()
        store.readerHeartbeat = now
        guard isActive, store.mode == .whileReading else { return }
        Task {
            await Self.offMain {
                do {
                    try FocusShield.startOneOff(FocusShield.readerActivity, from: now, to: now.addingTimeInterval(15 * 60))
                } catch {
                    FocusShield.logger.error("Reader safety wake-up not armed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }
}
