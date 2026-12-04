import Foundation

/// Focus reading state shared by the app and its three Screen Time extensions, in the app group's
/// defaults. Plain values only (no Screen Time types), so it is unit-tested with a test suite.
/// The app is the only writer of settings; extensions write the day record (escapes, temptations).
struct FocusStore {
    enum Key {
        static let switchedOn = "focus.switchedOn.v1"
        static let powerUpEnabled = "focus.powerUpEnabled.v1"
        static let mode = "focus.mode.v1"
        static let selection = "focus.selection.v1"
        static let record = "focus.dayRecord.v1"
        static let wordsToday = "focus.wordsToday.v1"
        static let wordsDay = "focus.wordsDay.v1"
        static let sessionEndsAt = "focus.sessionEndsAt.v1"
        static let readerOpen = "focus.readerOpen.v1"
        static let temptationsTotal = "focus.temptationsTotal.v1"
    }

    let defaults: UserDefaults
    init(defaults: UserDefaults = ReadingGoal.sharedDefaults) { self.defaults = defaults }

    var switchedOn: Bool {
        get { defaults.bool(forKey: Key.switchedOn) }
        nonmutating set { defaults.set(newValue, forKey: Key.switchedOn) }
    }
    /// Mirrored by the app from `PowerUpGate` (extensions can't check entitlements).
    var powerUpEnabled: Bool {
        get { defaults.bool(forKey: Key.powerUpEnabled) }
        nonmutating set { defaults.set(newValue, forKey: Key.powerUpEnabled) }
    }
    var mode: FocusMode {
        get { defaults.string(forKey: Key.mode).flatMap(FocusMode.init(rawValue:)) ?? .dailyGoal }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.mode) }
    }
    /// Encoded `FamilyActivitySelection` (opaque here).
    var selectionData: Data? {
        get { defaults.data(forKey: Key.selection) }
        nonmutating set { defaults.set(newValue, forKey: Key.selection) }
    }
    var record: FocusDayRecord? {
        get { defaults.data(forKey: Key.record).flatMap { try? JSONDecoder().decode(FocusDayRecord.self, from: $0) } }
        nonmutating set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.record) }
    }
    var sessionEndsAt: Date? {
        get { defaults.object(forKey: Key.sessionEndsAt) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Key.sessionEndsAt) }
    }
    var readerOpen: Bool {
        get { defaults.bool(forKey: Key.readerOpen) }
        nonmutating set { defaults.set(newValue, forKey: Key.readerOpen) }
    }
    /// All-time "Back to reading" taps (the day record resets at midnight).
    var temptationsTotal: Int {
        get { defaults.integer(forKey: Key.temptationsTotal) }
        nonmutating set { defaults.set(newValue, forKey: Key.temptationsTotal) }
    }

    /// The app saves today's words after each reading write; extensions read them.
    func saveWords(_ words: Double, day: FocusDay) {
        defaults.set(words, forKey: Key.wordsToday)
        defaults.set(day.key, forKey: Key.wordsDay)
    }

    /// Words saved for `today`; 0 when the saved count is from an earlier day (the extension runs at midnight).
    func wordsToday(_ today: FocusDay) -> Double {
        defaults.string(forKey: Key.wordsDay) == today.key ? defaults.double(forKey: Key.wordsToday) : 0
    }

    func inputs(auth: FocusAuth, hasSelection: Bool, now: Date, calendar: Calendar) -> FocusInputs {
        FocusInputs(
            powerUpEnabled: powerUpEnabled, switchedOn: switchedOn, auth: auth, hasSelection: hasSelection,
            mode: mode, wordsToday: wordsToday(FocusDay(now, calendar: calendar)),
            goalWords: ReadingGoal.dailyWords(in: defaults), now: now, calendar: calendar,
            record: record, sessionEndsAt: sessionEndsAt, readerOpen: readerOpen
        )
    }

    /// Counts a "Back to reading" tap on the shield.
    func resistTemptation(now: Date, calendar: Calendar) {
        record = FocusGate.resistTemptation(record, now: now, calendar: calendar)
        temptationsTotal += 1
    }
}
