import XCTest
import Combine
import IndieTestSupport
import IndieMetrics
@testable import FastTabMobile

/// Focus must cost nothing while off, and never rescan the log per reading write while on.
@MainActor
final class FocusCoordinatorTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("FocusCoordinatorTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func words(_ v: Double, at t: Date = Date()) -> [MetricEvent] {
        [MetricEvent(timestamp: t, subject: "s", metric: ReadingMetric.words, value: v)]
    }

    /// Lets queued main-actor tasks and the Focus queue run.
    private func settle(until done: @escaping @MainActor () -> Bool = { false }) async {
        for _ in 0..<40 where !done() { try? await Task.sleep(for: .milliseconds(25)) }
    }

    func testOffDoesNoWorkAcrossManyWrites() async {
        await withTestDefaults("FocusCoordOff") { d in
            let store = FocusStore(defaults: d, directory: dir)
            store.switchedOn = false
            store.shieldMayBeActive = false
            let fx = FakeEffects(), events = PassthroughSubject<[MetricEvent], Never>()
            let c = FocusCoordinator(store: store, effects: fx, events: events.eraseToAnyPublisher())
            c.start()
            for _ in 0..<50 { events.send(words(100)) }
            c.refresh()
            c.apply()
            await settle()
            XCTAssertEqual(fx.counts, .init(scans: 0, reapplies: 0, clears: 0))
        }
    }

    func testOffLaunchClearsLeftoversOnceThenNothing() async {
        await withTestDefaults("FocusCoordLeftover") { d in
            let store = FocusStore(defaults: d, directory: dir)  // flag never written: "maybe"
            let fx = FakeEffects(), events = PassthroughSubject<[MetricEvent], Never>()
            let c = FocusCoordinator(store: store, effects: fx, events: events.eraseToAnyPublisher())
            c.start()
            await settle { fx.counts.clears == 1 }
            for _ in 0..<20 { events.send(words(100)) }
            c.refresh()
            FocusCoordinator(store: store, effects: fx, events: events.eraseToAnyPublisher()).start()  // next launch
            await settle()
            XCTAssertEqual(fx.counts, .init(scans: 0, reapplies: 0, clears: 1))
        }
    }

    func testOnSeedsOnceAndCountsWritesWithoutRescanning() async {
        await withTestDefaults("FocusCoordOn") { d in
            let store = FocusStore(defaults: d, directory: dir)
            store.switchedOn = true
            let fx = FakeEffects(seedWords: 1_000), events = PassthroughSubject<[MetricEvent], Never>()
            let c = FocusCoordinator(store: store, effects: fx, events: events.eraseToAnyPublisher())
            c.start()
            await settle { c.wordsToday == 1_000 }
            for _ in 0..<30 { events.send(words(100)) }
            events.send(words(9_999, at: Date().addingTimeInterval(-3 * 86_400)))  // not today
            c.refresh()  // foreground, same day
            await settle { c.wordsToday == 4_000 }
            XCTAssertEqual(c.wordsToday, 4_000)
            XCTAssertEqual(fx.counts.scans, 1, "one seed per day, never per write")

            // Switching off: exactly one clear, then silence.
            c.setSwitchedOn(false)
            await settle { fx.counts.clears == 1 }
            let reapplies = fx.counts.reapplies
            for _ in 0..<20 { events.send(words(100)) }
            c.refresh()
            await settle()
            XCTAssertEqual(fx.counts.clears, 1)
            XCTAssertEqual(fx.counts.scans, 1)
            XCTAssertEqual(fx.counts.reapplies, reapplies)
        }
    }

    func testTallyNeedsSeedOnNewDay() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let d4 = cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 23))!
        var t = FocusWordTally()
        let e = FocusReadingLog.Entry(timestamp: d4, metric: FocusReadingLog.wordsMetric, value: 50)
        XCTAssertFalse(t.add([e], now: d4, calendar: cal), "not seeded")
        t.seed(FocusDay(d4, calendar: cal), words: 10)
        XCTAssertTrue(t.add([e], now: d4, calendar: cal))
        XCTAssertEqual(t.words, 60)
        XCTAssertTrue(t.needsSeed(FocusDay(d4.addingTimeInterval(3_600), calendar: cal)))
    }

    func testShieldDiffAppliesOnlyChanges() {
        var diff = FocusShieldDiff()
        XCTAssertTrue(diff.next(.clear))
        XCTAssertFalse(diff.next(.clear))
        XCTAssertTrue(diff.next(.shield(selectionData: Data([1]))))
        XCTAssertFalse(diff.next(.shield(selectionData: Data([1]))))
        XCTAssertTrue(diff.next(.shield(selectionData: Data([2]))), "new pick re-applies")
        diff.reset()
        XCTAssertTrue(diff.next(.shield(selectionData: Data([2]))))
    }
}

private final class FakeEffects: FocusEffects, @unchecked Sendable {
    struct Counts: Equatable { var scans = 0, reapplies = 0, clears = 0 }
    private let lock = NSLock()
    private var _counts = Counts()
    private let seedWords: Double
    init(seedWords: Double = 0) { self.seedWords = seedWords }
    var counts: Counts { lock.lock(); defer { lock.unlock() }; return _counts }
    private func bump(_ k: WritableKeyPath<Counts, Int>) { lock.lock(); _counts[keyPath: k] += 1; lock.unlock() }

    func wordsToday(now: Date, calendar: Calendar) -> Double { bump(\.scans); return seedWords }
    func reapply(_ store: FocusStore) -> FocusDecision? {
        bump(\.reapplies)
        return FocusDecision(state: .off, record: FocusDayRecord(day: FocusDay(Date(), calendar: .current)))
    }
    func clearAll() { bump(\.clears) }
}
