import XCTest
import IndieTestSupport
import IndieMetrics
@testable import FastTabMobile

/// App-group Focus store: what the extensions read (words of the right day, goal, record).
final class FocusStoreTests: XCTestCase {
    private let cal = Calendar(identifier: .gregorian)

    func testWordsFromEarlierDayReadAsZero() {
        withTestDefaults("FocusStoreWords") { d in
            let store = FocusStore(defaults: d)
            store.saveWords(1_234, day: FocusDay(key: "2026-12-04"))
            XCTAssertEqual(store.wordsToday(FocusDay(key: "2026-12-04")), 1_234)
            XCTAssertEqual(store.wordsToday(FocusDay(key: "2026-12-05")), 0)
        }
    }

    func testSettingsAndRecordRoundTrip() {
        withTestDefaults("FocusStoreRoundTrip") { d in
            let store = FocusStore(defaults: d)
            XCTAssertEqual(store.mode, .dailyGoal)
            store.mode = .timedSession
            store.switchedOn = true
            store.record = FocusDayRecord(day: FocusDay(key: "2026-12-04"), goalMet: true, escapeUses: 1)
            let again = FocusStore(defaults: d)
            XCTAssertEqual(again.mode, .timedSession)
            XCTAssertTrue(again.switchedOn)
            XCTAssertEqual(again.record?.escapeUses, 1)
        }
    }

    func testInputsUseGroupGoalAndTemptationsCount() {
        withTestDefaults("FocusStoreInputs") { d in
            let store = FocusStore(defaults: d)
            d.set(5_000, forKey: ReadingGoal.defaultsKey)
            let now = Date()
            store.saveWords(100, day: FocusDay(now, calendar: cal))
            let i = store.inputs(auth: .approved, hasSelection: true, now: now, calendar: cal)
            XCTAssertEqual(i.goalWords, 5_000)
            XCTAssertEqual(i.wordsToday, 100)
            store.resistTemptation(now: now, calendar: cal)
            store.resistTemptation(now: now, calendar: cal)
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
}
