import Foundation

/// Focus reading state shared by the app and its three Screen Time extensions, in the app group.
/// Plain values only (no Screen Time types), so it is unit-tested with a test suite and a temp folder.
///
/// - Settings live in the group's defaults; the app is their only writer.
/// - The day record and the all-time temptation count are written by several processes (app,
///   monitor, shield buttons), so they live in one JSON file changed only under an exclusive file
///   lock (`updateShared`): read, change, write as one step, never a stale read from another
///   process's defaults cache.
/// `@unchecked Sendable`: `UserDefaults` is thread-safe, and the shared file is guarded by its lock.
struct FocusStore: @unchecked Sendable {
    enum Key {
        static let switchedOn = "focus.switchedOn.v1"
        static let powerUpEnabled = "focus.powerUpEnabled.v1"
        static let mode = "focus.mode.v1"
        static let selection = "focus.selection.v1"
        /// Before the shared file: the day record lived here. Read once as a fallback.
        static let legacyRecord = "focus.dayRecord.v1"
        static let legacyTemptationsTotal = "focus.temptationsTotal.v1"
        static let wordsToday = "focus.wordsToday.v1"
        static let wordsDay = "focus.wordsDay.v1"
        static let sessionEndsAt = "focus.sessionEndsAt.v1"
        static let readerOpen = "focus.readerOpen.v1"
        static let readerHeartbeat = "focus.readerHeartbeat.v1"
        static let shieldMayBeActive = "focus.shieldMayBeActive.v1"
    }

    /// What several processes write: today's record and the all-time "Back to reading" count.
    struct Shared: Codable, Equatable {
        var record: FocusDayRecord?
        var temptationsTotal = 0
    }

    static let sharedFileName = "focus.shared.v1.json"
    static let lockFileName = "focus.shared.v1.lock"

    /// The shared file's lock was held by another process for longer than `lockTimeout`.
    struct LockTimeout: Error, LocalizedError {
        var errorDescription: String? { "Focus state is busy in another process" }
    }

    let defaults: UserDefaults
    /// Folder of the shared file, its lock and the reading log (the app group container).
    let directory: URL
    /// Longest wait for the cross-process lock; past it the change fails (callers keep the last state).
    let lockTimeout: TimeInterval

    init(defaults: UserDefaults = ReadingGoal.sharedDefaults, directory: URL = FocusStore.groupDirectory, lockTimeout: TimeInterval = 2) {
        self.defaults = defaults
        self.directory = directory
        self.lockTimeout = lockTimeout
    }

    static var groupDirectory: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ReadingGoal.appGroupIdentifier)
            ?? FileManager.default.temporaryDirectory
    }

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
    var sessionEndsAt: Date? {
        get { defaults.object(forKey: Key.sessionEndsAt) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Key.sessionEndsAt) }
    }
    var readerOpen: Bool {
        get { defaults.bool(forKey: Key.readerOpen) }
        nonmutating set { defaults.set(newValue, forKey: Key.readerOpen) }
    }
    /// Set while Focus is on (a shield or schedule may exist); lets an off launch skip all Screen
    /// Time calls unless something may be left over. Missing on installs from before this key:
    /// treated as "maybe" once, so a stale shield from an older build is still cleared.
    var shieldMayBeActive: Bool {
        get { defaults.object(forKey: Key.shieldMayBeActive) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.shieldMayBeActive) }
    }
    /// Last time the app confirmed the reader is still open (every few minutes while it is).
    var readerHeartbeat: Date? {
        get { defaults.object(forKey: Key.readerHeartbeat) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Key.readerHeartbeat) }
    }

    // MARK: - Shared file (cross-process)

    /// Today's record as last written (read-only snapshot; change it through `updateShared`).
    var record: FocusDayRecord? { readShared().record }
    /// All-time "Back to reading" taps (the day record resets at midnight).
    var temptationsTotal: Int { readShared().temptationsTotal }

    /// Reads, changes and writes the shared file as one step under an exclusive lock, so two
    /// processes never both spend the last escape or lose a temptation tap. Returns `body`'s result.
    /// Throws `LockTimeout` when the lock can't be had within `lockTimeout` (nothing is written).
    @discardableResult
    func updateShared<T>(_ body: (inout Shared) throws -> T) throws -> T {
        try withLock {
            var shared = readShared()
            let before = shared
            let result = try body(&shared)
            if shared != before { writeShared(shared) }
            return result
        }
    }

    private var sharedURL: URL { directory.appendingPathComponent(Self.sharedFileName) }

    private func readShared() -> Shared {
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: sharedURL), let s = try? decoder.decode(Shared.self, from: data) { return s }
        // Not written yet: carry over what an earlier version kept in defaults.
        return Shared(
            record: defaults.data(forKey: Key.legacyRecord).flatMap { try? decoder.decode(FocusDayRecord.self, from: $0) },
            temptationsTotal: defaults.integer(forKey: Key.legacyTemptationsTotal)
        )
    }

    private func writeShared(_ shared: Shared) {
        guard let data = try? JSONEncoder().encode(shared) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: sharedURL, options: .atomic)
    }

    /// `flock` on a lock file next to the shared file: exclusive across processes and threads
    /// (each call opens its own descriptor). Polls without blocking, up to `lockTimeout`. If the lock
    /// file can't be opened at all, runs unlocked rather than blocking the shield.
    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.appendingPathComponent(Self.lockFileName).path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { return try body() }
        defer { close(fd) }
        let deadline = Date().addingTimeInterval(lockTimeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, Date() < deadline else { throw LockTimeout() }
            usleep(5_000)
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    // MARK: - Words

    /// The app saves today's words after each reading write (a fallback for the log recount).
    func saveWords(_ words: Double, day: FocusDay) {
        defaults.set(words, forKey: Key.wordsToday)
        defaults.set(day.key, forKey: Key.wordsDay)
    }

    /// Today's words: recounted from the reading log in the app group (so reading synced or written
    /// while the app is closed counts), never below the app's saved count for today.
    func wordsToday(now: Date, calendar: Calendar) -> Double {
        let today = FocusDay(now, calendar: calendar)
        let cached = defaults.string(forKey: Key.wordsDay) == today.key ? defaults.double(forKey: Key.wordsToday) : 0
        let logged = FocusReadingLog.wordsToday(
            fileURL: directory.appendingPathComponent(FocusReadingLog.fileName), now: now, calendar: calendar
        ) ?? 0
        return max(cached, logged)
    }

    func inputs(auth: FocusAuth, hasSelection: Bool, now: Date, calendar: Calendar, record: FocusDayRecord?) -> FocusInputs {
        FocusInputs(
            powerUpEnabled: powerUpEnabled, switchedOn: switchedOn, auth: auth, hasSelection: hasSelection,
            mode: mode, wordsToday: wordsToday(now: now, calendar: calendar),
            goalWords: ReadingGoal.dailyWords(in: defaults), now: now, calendar: calendar,
            record: record, sessionEndsAt: sessionEndsAt, readerOpen: readerOpen, readerHeartbeat: readerHeartbeat
        )
    }

    func inputs(auth: FocusAuth, hasSelection: Bool, now: Date, calendar: Calendar) -> FocusInputs {
        inputs(auth: auth, hasSelection: hasSelection, now: now, calendar: calendar, record: record)
    }

    /// Counts a "Back to reading" tap on the shield.
    func resistTemptation(now: Date, calendar: Calendar) throws {
        try updateShared { s in
            s.record = FocusGate.resistTemptation(s.record, now: now, calendar: calendar)
            s.temptationsTotal += 1
        }
    }

    /// Spends one escape if the rules allow it right now, atomically across processes. Returns the
    /// new record, or nil when refused. `commit` runs inside the lock before the record is saved
    /// (e.g. scheduling the re-shield); if it throws, nothing is spent and the error propagates.
    func useEscape(decide: (FocusDayRecord?) -> FocusDecision, now: Date, commit: (FocusDayRecord) throws -> Void = { _ in }) throws -> FocusDayRecord? {
        try updateShared { s in
            guard let next = FocusGate.useEscape(decide(s.record), now: now) else { return nil }
            try commit(next)
            s.record = next
            return next
        }
    }
}
