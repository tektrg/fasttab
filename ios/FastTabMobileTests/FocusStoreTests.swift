import XCTest
import IndieTestSupport
import IndieMetrics
@testable import FastTabMobile

/// App-group Focus store: what the extensions read (words of the right day, goal, record).
final class FocusStoreTests: XCTestCase {
    private let cal = Calendar(identifier: .gregorian)
    /// Per-test temp folder for the shared file, its lock and the reading log; removed in tearDown.
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("FocusStoreTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func noon(_ day: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 12))! }

    func testWordsFromEarlierDayReadAsZero() {
        withTestDefaults("FocusStoreWords") { d in
            let store = FocusStore(defaults: d, directory: dir)
            store.saveWords(1_234, day: FocusDay(noon(4), calendar: cal))
            XCTAssertEqual(store.wordsToday(now: noon(4), calendar: cal), 1_234)
            XCTAssertEqual(store.wordsToday(now: noon(5), calendar: cal), 0)
        }
    }

    func testSettingsAndRecordRoundTrip() {
        withTestDefaults("FocusStoreRoundTrip") { d in
            let store = FocusStore(defaults: d, directory: dir)
            XCTAssertEqual(store.mode, .dailyGoal)
            store.mode = .timedSession
            store.switchedOn = true
            try! store.updateShared { $0.record = FocusDayRecord(day: FocusDay(key: "2026-12-04"), goalMet: true, escapeUses: 1) }
            let again = FocusStore(defaults: d, directory: dir)
            XCTAssertEqual(again.mode, .timedSession)
            XCTAssertTrue(again.switchedOn)
            XCTAssertEqual(again.record?.escapeUses, 1)
        }
    }

    func testInputsUseGroupGoalAndTemptationsCount() {
        withTestDefaults("FocusStoreInputs") { d in
            let store = FocusStore(defaults: d, directory: dir)
            d.set(5_000, forKey: ReadingGoal.defaultsKey)
            let now = Date()
            store.saveWords(100, day: FocusDay(now, calendar: cal))
            let i = store.inputs(auth: .approved, hasSelection: true, now: now, calendar: cal)
            XCTAssertEqual(i.goalWords, 5_000)
            XCTAssertEqual(i.wordsToday, 100)
            try! store.resistTemptation(now: now, calendar: cal)
            try! store.resistTemptation(now: now, calendar: cal)
            XCTAssertEqual(store.record?.temptationsResisted, 2)
            XCTAssertEqual(store.temptationsTotal, 2)
        }
    }

    @MainActor
    func testWordsTodayCountsOnlyTodaysWordEvents() {
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12))!
        let ev = { (t: Date, m: String, v: Double) in MetricEvent(timestamp: t, subject: "s", metric: m, value: v) }
        let events = [
            ev(now.addingTimeInterval(-3_600), ReadingMetric.words, 300),
            ev(now.addingTimeInterval(-86_400), ReadingMetric.words, 999),
            ev(now, ReadingMetric.finished, 1),
        ]
        XCTAssertEqual(FocusCoordinator.wordsToday(events, now: now, calendar: cal), 300)
    }

    // MARK: - Extensions recount today's words from the reading log

    func testLogFileNameAndMetricMatchTheApp() {
        XCTAssertEqual(FocusReadingLog.fileName, ReadingStatsRecorder.logFileName)
        XCTAssertEqual(FocusReadingLog.wordsMetric, ReadingMetric.words)
    }

    /// Contract: reads exactly what IndieMetrics' FileMetricEventLog writes.
    func testRecountsWordsFromRealLogFileWithoutTheAppsCache() async throws {
        let now = noon(4)
        let log = FileMetricEventLog(fileURL: dir.appendingPathComponent(FocusReadingLog.fileName))
        try await log.append([
            MetricEvent(timestamp: now.addingTimeInterval(-3_600), subject: "a", metric: ReadingMetric.words, value: 2_000, labels: ["host": "x.com"]),
            MetricEvent(timestamp: now.addingTimeInterval(-60), subject: "b", metric: ReadingMetric.words, value: 1_800),
            MetricEvent(timestamp: now.addingTimeInterval(-86_400), subject: "c", metric: ReadingMetric.words, value: 9_999),
            MetricEvent(timestamp: now, subject: "a", metric: ReadingMetric.finished, value: 1),
        ])
        withTestDefaults("FocusStoreLog") { d in
            let store = FocusStore(defaults: d, directory: dir)
            XCTAssertEqual(store.wordsToday(now: now, calendar: cal), 3_800, "app never saved a count")
            store.saveWords(5_000, day: FocusDay(now, calendar: cal))
            XCTAssertEqual(store.wordsToday(now: now, calendar: cal), 5_000, "never below the app's saved count")
            // Unlocks with the default 15-min goal, app closed.
            d.removeObject(forKey: FocusStore.Key.wordsToday)
            let i = store.inputs(auth: .approved, hasSelection: true, now: now, calendar: cal)
            XCTAssertEqual(FocusGate.evaluate(FocusInputs(
                powerUpEnabled: true, switchedOn: true, auth: .approved, hasSelection: true,
                wordsToday: i.wordsToday, goalWords: ReadingGoal.defaultDailyWords, now: now, calendar: cal, record: nil
            )).state, .goalMet)
        }
    }

    func testLogParserSkipsBadAndOtherLines() {
        let jsonl = Data("""
        {"labels":{},"metric":"read.words","subject":"a","timestamp":1000,"value":10}
        {"labels":{},"metric":"read.finished","subject":"a","timestamp":1000,"value":1}
        {"metric":"read.words","timest
        {"labels":{"title":"read.words"},"metric":"read.highlight","subject":"a","timestamp":1000,"value":1}

        """.utf8)
        XCTAssertEqual(FocusReadingLog.wordEntries(jsonl: jsonl), [.init(timestamp: Date(timeIntervalSince1970: 1000), metric: "read.words", value: 10)])
        XCTAssertNil(FocusReadingLog.wordsToday(fileURL: dir.appendingPathComponent("missing.jsonl"), now: Date(), calendar: cal))
    }

    /// Months of history: only today's lines (plus the one that ends the scan) are decoded,
    /// across chunk boundaries, with a partial last line from a crash.
    func testBackwardScanDecodesOnlyTodaysLines() throws {
        let now = noon(4)
        let start = cal.startOfDay(for: now)
        var text = ""
        for day in stride(from: 300, to: 0, by: -1) {
            for k in 0..<50 {
                let t = start.timeIntervalSince1970 - Double(day * 86_400) + Double(k * 60)
                text += #"{"labels":{"title":"an old title padding padding"},"metric":"read.words","subject":"s","timestamp":\#(t),"value":100}"# + "\n"
            }
        }
        for k in 0..<5 {
            let t = start.timeIntervalSince1970 + Double(k * 600)
            text += #"{"labels":{},"metric":"read.words","subject":"s","timestamp":\#(t),"value":700}"# + "\n"
            text += #"{"labels":{},"metric":"read.finished","subject":"s","timestamp":\#(t),"value":1}"# + "\n"
        }
        text += #"{"metric":"read.words","times"#  // crash mid-write
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(FocusReadingLog.fileName)
        try Data(text.utf8).write(to: url)
        let scan = try XCTUnwrap(FocusReadingLog.scanToday(fileURL: url, now: now, calendar: cal, chunkSize: 300))
        XCTAssertEqual(scan.words, 3_500)
        XCTAssertLessThanOrEqual(scan.linesDecoded, 62, "10 today + partial + yesterday's 50 (late-write slack) + the line that stops it; not 15,000")
        // Whole-day file (no older line to stop at) still sums correctly from the file start.
        try Data(text.components(separatedBy: "\n").suffix(11).joined(separator: "\n").utf8).write(to: url)
        XCTAssertEqual(FocusReadingLog.scanToday(fileURL: url, now: now, calendar: cal, chunkSize: 7)?.words, 3_500)
    }

    // MARK: - Cross-process day record

    /// Many writers at once (stand-ins for app + shield + monitor, each with its own lock handle):
    /// only two escapes are ever spent and no temptation tap is lost.
    func testConcurrentEscapesAndTapsAreAtomic() {
        withTestDefaults("FocusStoreRace") { d in
            let now = noon(4)
            let decide: (FocusDayRecord?) -> FocusDecision = { r in
                FocusGate.evaluate(FocusInputs(powerUpEnabled: true, switchedOn: true, auth: .approved, hasSelection: true,
                                               wordsToday: 0, goalWords: 3_750, now: now, calendar: self.cal, record: r))
            }
            let granted = Counter()
            DispatchQueue.concurrentPerform(iterations: 40) { i in
                let store = FocusStore(defaults: d, directory: dir, lockTimeout: 30)
                if i.isMultiple(of: 2) {
                    try! store.resistTemptation(now: now, calendar: cal)
                } else {
                    // Each escape ends at once (as if 15 min passed) so the gate would allow another.
                    let later = now.addingTimeInterval(Double(i))
                    if try! store.useEscape(decide: { r in
                        var r = r; r?.escapeUntil = nil
                        return decide(r)
                    }, now: later, commit: { _ in }) != nil { granted.add() }
                }
            }
            let store = FocusStore(defaults: d, directory: dir)
            XCTAssertEqual(granted.value, FocusGate.maxEscapesPerDay)
            XCTAssertEqual(store.record?.escapeUses, FocusGate.maxEscapesPerDay)
            XCTAssertEqual(store.record?.temptationsResisted, 20)
            XCTAssertEqual(store.temptationsTotal, 20)
        }
    }

    func testEscapeNotSpentWhenScheduleFails() throws {
        struct ScheduleError: Error {}
        try withTestDefaults("FocusStoreEscapeFail") { d in
            let now = noon(4)
            let store = FocusStore(defaults: d, directory: dir)
            let decide: (FocusDayRecord?) -> FocusDecision = { r in
                FocusGate.evaluate(FocusInputs(powerUpEnabled: true, switchedOn: true, auth: .approved, hasSelection: true,
                                               wordsToday: 0, goalWords: 3_750, now: now, calendar: self.cal, record: r))
            }
            XCTAssertThrowsError(try store.useEscape(decide: decide, now: now) { _ in throw ScheduleError() })
            XCTAssertEqual(store.record?.escapeUses ?? 0, 0)
            XCTAssertNotNil(try store.useEscape(decide: decide, now: now) { _ in })
            XCTAssertEqual(store.record?.escapeUses, 1)
        }
    }

    /// A lock held elsewhere never blocks forever: the change fails after the timeout, writes nothing.
    func testLockTimeoutFailsInsteadOfWaitingForever() {
        withTestDefaults("FocusStoreLockTimeout") { d in
            let holder = FocusStore(defaults: d, directory: dir)
            let waiter = FocusStore(defaults: d, directory: dir, lockTimeout: 0.1)
            try! holder.updateShared { _ in
                let started = Date()
                XCTAssertThrowsError(try waiter.resistTemptation(now: noon(4), calendar: cal)) {
                    XCTAssertTrue($0 is FocusStore.LockTimeout)
                }
                XCTAssertLessThan(Date().timeIntervalSince(started), 1)
            }
            XCTAssertEqual(waiter.temptationsTotal, 0)
            try! waiter.resistTemptation(now: noon(4), calendar: cal)
            XCTAssertEqual(waiter.temptationsTotal, 1)
        }
    }

    func testLegacyDefaultsRecordIsCarriedOver() {
        withTestDefaults("FocusStoreLegacy") { d in
            let old = FocusDayRecord(day: FocusDay(key: "2026-12-04"), escapeUses: 1)
            d.set(try? JSONEncoder().encode(old), forKey: FocusStore.Key.legacyRecord)
            d.set(7, forKey: FocusStore.Key.legacyTemptationsTotal)
            let store = FocusStore(defaults: d, directory: dir)
            XCTAssertEqual(store.record, old)
            try! store.resistTemptation(now: noon(4), calendar: cal)
            XCTAssertEqual(store.temptationsTotal, 8)
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
