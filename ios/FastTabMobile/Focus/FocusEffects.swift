import Foundation

/// The costly things Focus does (log scan, Screen Time), behind one seam so tests can count them.
protocol FocusEffects: Sendable {
    /// Today's words from the reading log (bounded backward scan). Blocking: call off main.
    func wordsToday(now: Date, calendar: Calendar) -> Double
    /// Re-check and shield/clear if the plan changed (`FocusShield.reapply`). Blocking: call off main.
    func reapply(_ store: FocusStore) -> FocusDecision?
    /// Clear the shield and stop every schedule. Blocking: call off main.
    func clearAll()
}

struct LiveFocusEffects: FocusEffects {
    func wordsToday(now: Date, calendar: Calendar) -> Double {
        FocusReadingLog.wordsToday(
            fileURL: FocusStore.groupDirectory.appendingPathComponent(FocusReadingLog.fileName), now: now, calendar: calendar
        ) ?? 0
    }
    /// Without FOCUS_SCREEN_TIME (the shipped app) `FocusShield` is the no-op stub.
    func reapply(_ store: FocusStore) -> FocusDecision? { FocusShield.reapply(store) }
    func clearAll() { FocusShield.clearAll() }
}

/// Running total of today's words, fed by each reading write; seeded from the log once per day.
struct FocusWordTally: Equatable, Sendable {
    private(set) var day: FocusDay?
    private(set) var words: Double = 0

    /// True until seeded for `today` (first use, or the day rolled over).
    func needsSeed(_ today: FocusDay) -> Bool { day != today }

    mutating func seed(_ today: FocusDay, words: Double) {
        day = today
        self.words = words
    }

    /// Adds today's word events. False when not seeded for today (caller seeds instead; nothing added).
    mutating func add(_ entries: [FocusReadingLog.Entry], now: Date, calendar: Calendar) -> Bool {
        guard !needsSeed(FocusDay(now, calendar: calendar)) else { return false }
        words += FocusReadingLog.wordsToday(entries, now: now, calendar: calendar)
        return true
    }
}
