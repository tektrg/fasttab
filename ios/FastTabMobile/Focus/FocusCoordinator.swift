import Foundation
import Combine
import FamilyControls
import IndieMetrics
import IndiePowerUps

/// App side of Focus reading: keeps the app-group store current (today's words, power-up, reader
/// open) and re-runs `FocusShield.reapply` on foreground, after each reading write and on settings
/// changes. Status itself is owned by `FocusGate`; this only feeds it and publishes the result.
@MainActor
final class FocusCoordinator: ObservableObject {
    static let shared = FocusCoordinator()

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
    private var subscriptions = Set<AnyCancellable>()
    private var reload: Task<Void, Never>?

    init(store: FocusStore = FocusStore()) { self.store = store }

    var isPowerUpEnabled: Bool { Self.gate.isEnabled(.focusShield) }
    var selection: FamilyActivitySelection { FocusShield.selection(store) }
    var goalWords: Int { ReadingGoal.dailyWords(in: store.defaults) }
    /// Screen Time + file-lock work runs here, never on the main thread (UI never waits), one at a time.
    private static let queue = DispatchQueue(label: "app.theindie.FastTabMobile.focus", qos: .userInitiated)
    private var applyGeneration = 0

    /// Runs blocking Focus work on the serial Focus queue.
    private nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }

    func start() {
        guard subscriptions.isEmpty else { return }
        ReadingStatsRecorder.shared.writesLanded
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &subscriptions)
        refresh()
    }

    /// Today's words from the reading log, then re-evaluate. Run on foreground too (new day, revoked auth).
    func refresh() {
        reload?.cancel()
        reload = Task {
            let recorder = ReadingStatsRecorder.shared
            await recorder.waitForPendingWrites()
            let events = (try? await recorder.log.loadEvents()) ?? []
            guard !Task.isCancelled else { return }
            let calendar = Calendar.current, now = Date()
            let words = Self.wordsToday(events, now: now, calendar: calendar)
            store.saveWords(words, day: FocusDay(now, calendar: calendar))
            wordsToday = words
            apply()
        }
    }

    /// Same rule the extensions use on the log file (`FocusReadingLog`).
    static func wordsToday(_ events: [MetricEvent], now: Date, calendar: Calendar) -> Double {
        FocusReadingLog.wordsToday(
            events.lazy.map { FocusReadingLog.Entry(timestamp: $0.timestamp, metric: $0.metric, value: $0.value) },
            now: now, calendar: calendar
        )
    }

    /// Re-evaluates and shields/clears with what the store holds now, off the main thread; the
    /// newest call's result is published. A lock timeout keeps the last shown state (logged there).
    func apply() {
        store.powerUpEnabled = isPowerUpEnabled
        auth = FocusShield.auth
        applyGeneration += 1
        let generation = applyGeneration, store = store
        Task {
            let (decision, total) = await Self.offMain { (FocusShield.reapply(store), store.temptationsTotal) }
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
        try? await AuthorizationCenter.shared.requestAuthorization(for: .individual)
        if FocusShield.auth == .approved, store.switchedOn { await startDailyMonitoring() }
        apply()
    }

    func setSwitchedOn(_ on: Bool) {
        store.switchedOn = on
        if on {
            Task { await startDailyMonitoring() }
        } else {
            store.sessionEndsAt = nil
            Task { await Self.offMain { FocusShield.stopAllMonitoring() } }
        }
        apply()
    }

    private func startDailyMonitoring() async {
        let started = await Self.offMain { FocusShield.startDailyMonitoring() }
        guard !started else { return }
        notice = "Screen Time didn't accept the midnight re-check, so blocking may not restart tomorrow. Check Screen Time permission in Settings, then turn Focus off and on."
    }

    func setSelection(_ selection: FamilyActivitySelection) {
        store.selectionData = try? JSONEncoder().encode(selection)
        apply()
    }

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
            Task { await Self.offMain { FocusShield.stopMonitoring(FocusShield.readerActivity) } }
        }
        apply()
    }

    /// While the reader is open: "still here", and push the 15-min safety wake-up forward. If the
    /// app is killed, the wake-up fires, the monitor sees the stale beat and unshields (FocusGate).
    private func beat() {
        guard presence.isReading else { return }
        let now = Date()
        store.readerHeartbeat = now
        guard store.switchedOn, store.mode == .whileReading else { return }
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
