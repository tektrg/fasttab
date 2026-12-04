import Foundation

/// Focus reading: picked apps stay blocked (Screen Time shield) until today's reading goal is met.
///
/// Pure rules, no Screen Time imports, so the app and all three Focus extensions compile it and the
/// tests run headless. One function (`evaluate`) owns the status; everything that shields or
/// unshields asks it.
enum FocusMode: String, CaseIterable, Codable, Sendable {
    /// Default: blocked each day until the daily word goal is met, then free till midnight.
    case dailyGoal
    /// Blocked from "Start" until the chosen session length ends (25/45/60 min).
    case timedSession
    /// Blocked while the reader is open (best effort: ends when the reader closes or the app leaves).
    case whileReading
}

/// Screen Time permission, mirrored from `AuthorizationCenter` so the rules stay import-free.
enum FocusAuth: String, Codable, Sendable { case notDetermined, denied, approved }

/// Calendar day in the device's current calendar and time zone ("2026-12-04").
/// A string, not a `Date`, so a time-zone change compares days the way the user sees them.
struct FocusDay: Hashable, Codable, Sendable, CustomStringConvertible {
    let key: String
    init(_ date: Date, calendar: Calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        key = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    init(key: String) { self.key = key }
    var description: String { key }
}

/// Day-scoped facts the rules need to remember between evaluations (stored in the app group).
struct FocusDayRecord: Equatable, Codable, Sendable {
    var day: FocusDay
    /// Latched the first time today's goal is met: the same day is never shielded again,
    /// even if the goal is raised afterwards.
    var goalMet = false
    var escapeUses = 0
    var escapeUntil: Date?
    /// Taps on "Back to reading" on the shield.
    var temptationsResisted = 0

    /// Today's record: carried over when it is still the same day, a fresh one otherwise.
    static func current(_ stored: FocusDayRecord?, today: FocusDay) -> FocusDayRecord {
        if let stored, stored.day == today { return stored }
        return FocusDayRecord(day: today)
    }
}

enum FocusStatus: Equatable, Sendable {
    /// Power-up off, switched off, no apps picked, or the mode is idle (no session / reader closed).
    case off
    /// Switched on but Screen Time permission is missing or was revoked.
    case needsPermission
    case shielding
    case goalMet
    case escapeHatch(until: Date)
}

struct FocusInputs: Equatable, Sendable {
    var powerUpEnabled: Bool
    /// The user's Focus switch in More.
    var switchedOn: Bool
    var auth: FocusAuth
    var hasSelection: Bool
    var mode: FocusMode = .dailyGoal
    var wordsToday: Double
    var goalWords: Int
    var now: Date
    var calendar: Calendar
    var record: FocusDayRecord?
    /// Timed session end, when one is running.
    var sessionEndsAt: Date?
    var readerOpen = false
    /// Last "reader still open" beat from the app. A stale beat means the app was killed with the reader open.
    var readerHeartbeat: Date?
}

struct FocusDecision: Equatable, Sendable {
    let state: FocusStatus
    /// Today's record after this evaluation (goal latch, day roll-over). Persist it.
    let record: FocusDayRecord
    var shouldShield: Bool { state == .shielding }
}

enum FocusGate {
    static let wordsPerMinute = 250
    static let escapeMinutes = 15
    static let maxEscapesPerDay = 2
    static let sessionLengths = [25, 45, 60]
    /// Screen Time can wake the monitor slightly before an interval's end. Anything ending within
    /// this many seconds counts as ended, so that wake-up is never wasted.
    static let wakeTolerance: TimeInterval = 60

    /// Whether something ending at `end` is over at `now` (with the wake tolerance).
    /// While-reading mode: the app beats every `readerHeartbeatEvery` while the reader is open and
    /// arms a 15-min wake-up each time; a beat older than this means the app is gone.
    static let readerHeartbeatEvery: TimeInterval = 5 * 60
    static let readerStaleAfter: TimeInterval = 10 * 60

    static func hasEnded(_ end: Date, now: Date) -> Bool { end <= now.addingTimeInterval(wakeTolerance) }

    static func evaluate(_ input: FocusInputs) -> FocusDecision {
        let today = FocusDay(input.now, calendar: input.calendar)
        var record = FocusDayRecord.current(input.record, today: today)
        if input.goalWords > 0, input.wordsToday >= Double(input.goalWords) { record.goalMet = true }
        if let until = record.escapeUntil, hasEnded(until, now: input.now) { record.escapeUntil = nil }

        guard input.powerUpEnabled, input.switchedOn else { return FocusDecision(state: .off, record: record) }
        guard input.auth == .approved else { return FocusDecision(state: .needsPermission, record: record) }
        guard input.hasSelection else { return FocusDecision(state: .off, record: record) }

        switch input.mode {
        case .dailyGoal:
            if record.goalMet { return FocusDecision(state: .goalMet, record: record) }
        case .timedSession:
            guard let end = input.sessionEndsAt, !hasEnded(end, now: input.now) else { return FocusDecision(state: .off, record: record) }
        case .whileReading:
            guard input.readerOpen, let beat = input.readerHeartbeat,
                  input.now.timeIntervalSince(beat) < readerStaleAfter else { return FocusDecision(state: .off, record: record) }
        }
        if let until = record.escapeUntil { return FocusDecision(state: .escapeHatch(until: until), record: record) }
        return FocusDecision(state: .shielding, record: record)
    }

    /// Escapes left today (for the shield's "Unblock 15 min" button).
    static func escapesLeft(_ record: FocusDayRecord?, now: Date, calendar: Calendar) -> Int {
        let r = FocusDayRecord.current(record, today: FocusDay(now, calendar: calendar))
        return max(0, maxEscapesPerDay - r.escapeUses)
    }

    /// Unblocks for 15 min while shielding. Nil when not shielding or today's escapes are used up.
    static func useEscape(_ decision: FocusDecision, now: Date) -> FocusDayRecord? {
        guard decision.state == .shielding, decision.record.escapeUses < maxEscapesPerDay else { return nil }
        var record = decision.record
        record.escapeUses += 1
        record.escapeUntil = now.addingTimeInterval(TimeInterval(escapeMinutes * 60))
        return record
    }

    /// Counts one "Back to reading" tap on today's record.
    static func resistTemptation(_ record: FocusDayRecord?, now: Date, calendar: Calendar) -> FocusDayRecord {
        var r = FocusDayRecord.current(record, today: FocusDay(now, calendar: calendar))
        r.temptationsResisted += 1
        return r
    }

    static func minutes(words: Double) -> Int { max(0, Int(words) / wordsPerMinute) }
    static func goalMinutes(words: Int) -> Int { max(1, (words + wordsPerMinute - 1) / wordsPerMinute) }

    /// "8 of 15 min read".
    static func progressLabel(wordsToday: Double, goalWords: Int) -> String {
        let goal = goalMinutes(words: goalWords)
        return "\(min(minutes(words: wordsToday), goal)) of \(goal) min read"
    }

    /// One line for the More tab and the shield.
    static func statusLabel(_ state: FocusStatus, wordsToday: Double, goalWords: Int, sessionEndsAt: Date?) -> String {
        switch state {
        case .off: return "Off"
        case .needsPermission: return "Needs Screen Time permission"
        case .goalMet: return "Goal met. Apps unlocked till midnight"
        case .escapeHatch(let until): return "Unblocked until \(until.formatted(date: .omitted, time: .shortened))"
        case .shielding:
            if let sessionEndsAt { return "Focus session until \(sessionEndsAt.formatted(date: .omitted, time: .shortened))" }
            return progressLabel(wordsToday: wordsToday, goalWords: goalWords)
        }
    }
}

/// What the shield should be, so Screen Time is only called when it changes (each call costs IPC
/// and can wake the whole Screen Time stack).
enum FocusShieldPlan: Equatable, Sendable {
    case clear
    /// Shield the picked apps (`selectionData` is the encoded selection, so a new pick re-applies).
    case shield(selectionData: Data?)

    init(_ decision: FocusDecision, selectionData: Data?) {
        self = decision.shouldShield ? .shield(selectionData: selectionData) : .clear
    }
}

/// Remembers the last plan applied in this process; `next` says whether a new plan needs applying.
struct FocusShieldDiff: Sendable {
    private(set) var lastApplied: FocusShieldPlan?

    /// True (and remembered) when `plan` differs from what was last applied.
    mutating func next(_ plan: FocusShieldPlan) -> Bool {
        guard plan != lastApplied else { return false }
        lastApplied = plan
        return true
    }

    /// Forget, so the next plan is applied (after an outside clear).
    mutating func reset() { lastApplied = nil }
}
