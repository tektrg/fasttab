import Foundation
import OSLog
// Screen Time is compiled only where FOCUS_SCREEN_TIME is set (the three Focus extensions). The
// app ships without it: App Store review rejects an app that links Screen Time frameworks without
// the Family Controls entitlement (build 17, 2026-12-18). Re-enable steps: ios/project.yml.
#if FOCUS_SCREEN_TIME
import FamilyControls
import ManagedSettings
import DeviceActivity

/// The Screen Time side of Focus reading: turns a `FocusGate` decision into a shield and keeps the
/// schedules that wake the monitor extension (midnight, end of an escape, end of a timed session).
/// Every caller (app, monitor, shield action) goes through `reapply`, so they never disagree.
enum FocusShield {
    static let dailyActivity = DeviceActivityName("focus.daily")
    static let escapeActivity = DeviceActivityName("focus.escape")
    static let sessionActivity = DeviceActivityName("focus.session")
    /// While-reading safety net: re-armed by the app on every reader heartbeat; if the app dies, it
    /// ends ≤15 min later and the monitor sees the stale heartbeat and unshields.
    static let readerActivity = DeviceActivityName("focus.reader")

    /// Outcome of an escape request, for the app to tell the user.
    enum EscapeOutcome: Equatable, Sendable { case granted, notAllowed, failed(String) }
    private static let settings = ManagedSettingsStore(named: ManagedSettingsStore.Name("focus"))
    static let logger = Logger(subsystem: "app.theindie.FastTabMobile", category: "Focus")

    static var auth: FocusAuth {
        switch AuthorizationCenter.shared.authorizationStatus {
        case .approved: return .approved
        case .denied: return .denied
        default: return .notDetermined
        }
    }

    static func selection(_ store: FocusStore) -> FamilyActivitySelection {
        store.selectionData.flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) } ?? FamilyActivitySelection()
    }

    static func hasSelection(_ s: FamilyActivitySelection) -> Bool {
        !s.applicationTokens.isEmpty || !s.categoryTokens.isEmpty || !s.webDomainTokens.isEmpty
    }

    static func decision(_ store: FocusStore, record: FocusDayRecord?, now: Date = Date(), calendar: Calendar = .current) -> FocusDecision {
        FocusGate.evaluate(store.inputs(auth: auth, hasSelection: hasSelection(selection(store)), now: now, calendar: calendar, record: record))
    }

    static func decision(_ store: FocusStore, now: Date = Date(), calendar: Calendar = .current) -> FocusDecision {
        decision(store, record: store.record, now: now, calendar: calendar)
    }

    /// Re-evaluates, saves today's record and shields or clears. Safe to call any time, from any process:
    /// the record is read and saved under the store's cross-process lock. Blocking (file lock, log
    /// recount): never call on the main thread. Nil when the lock timed out: the shield is left as
    /// it was (logged); the next wake-up or foreground tries again.
    @discardableResult
    static func reapply(_ store: FocusStore = FocusStore(), now: Date = Date(), calendar: Calendar = .current) -> FocusDecision? {
        let d: FocusDecision
        do {
            d = try store.updateShared { s -> FocusDecision in
                let fresh = decision(store, record: s.record, now: now, calendar: calendar)
                s.record = fresh.record
                return fresh
            }
        } catch {
            logger.error("Focus re-check skipped, shield left as is: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard shieldDiff(FocusShieldPlan(d, selectionData: store.selectionData)) else { return d }
        if d.shouldShield {
            let s = selection(store)
            settings.shield.applications = s.applicationTokens.isEmpty ? nil : s.applicationTokens
            settings.shield.applicationCategories = s.categoryTokens.isEmpty ? nil : .specific(s.categoryTokens)
            settings.shield.webDomains = s.webDomainTokens.isEmpty ? nil : s.webDomainTokens
            settings.shield.webDomainCategories = s.categoryTokens.isEmpty ? nil : .specific(s.categoryTokens)
        } else {
            settings.clearAllSettings()
        }
        return d
    }

    /// Unblocks for 15 min (max 2 a day). Called only from the app, off the main thread (never from
    /// the shield): the re-shield schedule is started first, and if Screen Time refuses it the escape
    /// is not spent, so apps are never left unblocked with nothing to wake the monitor.
    static func useEscape(_ store: FocusStore = FocusStore(), now: Date = Date()) -> EscapeOutcome {
        do {
            let record = try store.useEscape(decide: { decision(store, record: $0, now: now) }, now: now) { next in
                guard let until = next.escapeUntil else { return }
                try startOneOff(escapeActivity, from: now, to: until)
            }
            guard record != nil else { return .notAllowed }
        } catch {
            logger.error("Escape refused: \(error.localizedDescription, privacy: .public)")
            return .failed(error.localizedDescription)
        }
        reapply(store, now: now)
        return .granted
    }

    /// Daily wake-up at midnight so a new day re-shields with the app closed. Monitoring needs approval.
    @discardableResult
    static func startDailyMonitoring() -> Bool {
        let schedule = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 0, minute: 0), intervalEnd: DateComponents(hour: 23, minute: 59), repeats: true
        )
        do {
            try DeviceActivityCenter().startMonitoring(dailyActivity, during: schedule)
            return true
        } catch {
            logger.error("Daily Focus monitoring failed to start: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Per-process memory of the last applied shield (see `FocusShieldDiff`).
    private static let diffLock = NSLock()
    nonisolated(unsafe) private static var diff = FocusShieldDiff()
    private static func shieldDiff(_ plan: FocusShieldPlan) -> Bool {
        diffLock.lock(); defer { diffLock.unlock() }
        return diff.next(plan)
    }

    /// Clears the shield and stops every schedule: Focus is off. Used once when switched off (or at
    /// launch if a previous on-state may have left them behind), never on a routine path.
    static func clearAll() {
        settings.clearAllSettings()
        stopAllMonitoring()
        diffLock.lock(); diff.reset(); _ = diff.next(.clear); diffLock.unlock()
    }

    static func stopMonitoring(_ name: DeviceActivityName) {
        DeviceActivityCenter().stopMonitoring([name])
    }

    static func stopAllMonitoring() {
        DeviceActivityCenter().stopMonitoring([dailyActivity, escapeActivity, sessionActivity, readerActivity])
    }

    /// One interval ending at `end` (Screen Time's minimum is 15 min); its end wakes the monitor.
    static func startOneOff(_ name: DeviceActivityName, from start: Date, to end: Date, calendar: Calendar = .current) throws {
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let schedule = DeviceActivitySchedule(
            intervalStart: calendar.dateComponents(parts, from: start),
            intervalEnd: calendar.dateComponents(parts, from: max(end, start.addingTimeInterval(15 * 60))),
            repeats: false
        )
        let center = DeviceActivityCenter()
        center.stopMonitoring([name])
        try center.startMonitoring(name, during: schedule)
    }
}
#else
/// No-Screen-Time build (the app while Focus reading is hidden): same calls, nothing shielded or
/// scheduled, permission never granted. `FocusCoordinator.isAvailable` keeps callers away anyway.
enum FocusShield {
    struct Unavailable: Error, LocalizedError {
        var errorDescription: String? { "Screen Time isn't available in this version" }
    }
    static let dailyActivity = "focus.daily"
    static let escapeActivity = "focus.escape"
    static let sessionActivity = "focus.session"
    static let readerActivity = "focus.reader"

    enum EscapeOutcome: Equatable, Sendable { case granted, notAllowed, failed(String) }
    static let logger = Logger(subsystem: "app.theindie.FastTabMobile", category: "Focus")
    static var auth: FocusAuth { .notDetermined }

    @discardableResult
    static func reapply(_ store: FocusStore = FocusStore(), now: Date = Date(), calendar: Calendar = .current) -> FocusDecision? { nil }
    static func useEscape(_ store: FocusStore = FocusStore(), now: Date = Date()) -> EscapeOutcome { .notAllowed }
    @discardableResult
    static func startDailyMonitoring() -> Bool { false }
    static func clearAll() {}
    static func stopMonitoring(_ name: String) {}
    static func stopAllMonitoring() {}
    static func startOneOff(_ name: String, from start: Date, to end: Date, calendar: Calendar = .current) throws {
        throw Unavailable()
    }
}
#endif
