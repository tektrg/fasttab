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

    let store: FocusStore
    private var subscriptions = Set<AnyCancellable>()
    private var reload: Task<Void, Never>?

    init(store: FocusStore = FocusStore()) { self.store = store }

    var isPowerUpEnabled: Bool { Self.gate.isEnabled(.focusShield) }
    var selection: FamilyActivitySelection { FocusShield.selection(store) }
    var goalWords: Int { ReadingGoal.dailyWords(in: store.defaults) }
    var record: FocusDayRecord? { store.record }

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

    /// Re-evaluates and shields/clears with what the store holds now.
    func apply() {
        store.powerUpEnabled = isPowerUpEnabled
        auth = FocusShield.auth
        state = FocusShield.reapply(store).state
    }

    // MARK: - Settings (More → Focus)

    func requestAuthorization() async {
        try? await AuthorizationCenter.shared.requestAuthorization(for: .individual)
        if FocusShield.auth == .approved, store.switchedOn { FocusShield.startDailyMonitoring() }
        apply()
    }

    func setSwitchedOn(_ on: Bool) {
        store.switchedOn = on
        if on { FocusShield.startDailyMonitoring() } else { FocusShield.stopAllMonitoring(); store.sessionEndsAt = nil }
        apply()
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

    func startSession(minutes: Int) {
        let now = Date(), end = now.addingTimeInterval(TimeInterval(minutes * 60))
        do {
            try FocusShield.startOneOff(FocusShield.sessionActivity, from: now, to: end)
        } catch {
            // Without the end-of-session wake-up apps would stay blocked with the app closed.
            FocusShield.logger.error("Focus session not started: \(error.localizedDescription, privacy: .public)")
            return
        }
        store.sessionEndsAt = end
        apply()
    }

    func endSession() {
        store.sessionEndsAt = nil
        apply()
    }

    func useEscape() {
        FocusShield.useEscape(store)
        apply()
    }

    // MARK: - Reader presence (while-reading mode)

    private var presence = ReaderPresence()

    func readerOpened() { updatePresence { $0.readerOpened() } }
    func readerClosed() { updatePresence { $0.readerClosed() } }
    /// Reader's scene went active or to the background (`.inactive` is ignored by the caller).
    func readerScene(active: Bool) { updatePresence { $0.scene(active: active) } }

    private func updatePresence(_ change: (inout ReaderPresence) -> Void) {
        change(&presence)
        guard store.readerOpen != presence.isReading else { return }
        store.readerOpen = presence.isReading
        apply()
    }
}
