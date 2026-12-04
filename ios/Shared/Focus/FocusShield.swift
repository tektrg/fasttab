import Foundation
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
    private static let settings = ManagedSettingsStore(named: ManagedSettingsStore.Name("focus"))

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

    static func decision(_ store: FocusStore, now: Date = Date(), calendar: Calendar = .current) -> FocusDecision {
        FocusGate.evaluate(store.inputs(auth: auth, hasSelection: hasSelection(selection(store)), now: now, calendar: calendar))
    }

    /// Re-evaluates, saves today's record and shields or clears. Safe to call any time, from any process.
    @discardableResult
    static func reapply(_ store: FocusStore = FocusStore(), now: Date = Date(), calendar: Calendar = .current) -> FocusDecision {
        let d = decision(store, now: now, calendar: calendar)
        if d.record != store.record { store.record = d.record }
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

    /// Unblocks for 15 min (max 2 a day) and schedules the re-shield. False when not allowed.
    @discardableResult
    static func useEscape(_ store: FocusStore = FocusStore(), now: Date = Date()) -> Bool {
        guard let record = FocusGate.useEscape(decision(store, now: now), now: now), let until = record.escapeUntil else { return false }
        store.record = record
        reapply(store, now: now)
        startOneOff(escapeActivity, from: now, to: until)
        return true
    }

    /// Daily wake-up at midnight so a new day re-shields with the app closed. Monitoring needs approval.
    static func startDailyMonitoring() {
        let schedule = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 0, minute: 0), intervalEnd: DateComponents(hour: 23, minute: 59), repeats: true
        )
        try? DeviceActivityCenter().startMonitoring(dailyActivity, during: schedule)
    }

    static func stopAllMonitoring() {
        DeviceActivityCenter().stopMonitoring([dailyActivity, escapeActivity, sessionActivity])
    }

    /// One interval ending at `end` (Screen Time's minimum is 15 min); its end wakes the monitor.
    static func startOneOff(_ name: DeviceActivityName, from start: Date, to end: Date, calendar: Calendar = .current) {
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let schedule = DeviceActivitySchedule(
            intervalStart: calendar.dateComponents(parts, from: start),
            intervalEnd: calendar.dateComponents(parts, from: max(end, start.addingTimeInterval(15 * 60))),
            repeats: false
        )
        let center = DeviceActivityCenter()
        center.stopMonitoring([name])
        try? center.startMonitoring(name, during: schedule)
    }
}
