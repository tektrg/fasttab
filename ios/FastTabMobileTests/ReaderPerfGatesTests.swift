import XCTest
import Combine
@testable import FastTabMobile

/// Guards for the reader "laggy highlight / phone heats near the end of long articles" fix.
@MainActor
final class ReaderPerfGatesTests: XCTestCase {

    // MARK: - End zone: one signal, one threshold

    func testEndZoneEnterAndExitWithDeadBand() {
        var zone = ReaderEndZone()
        XCTAssertNil(zone.update(progress: 0.5))
        XCTAssertEqual(zone.update(progress: 0.90), true)
        XCTAssertNil(zone.update(progress: 0.89), "inside the dead band: no flip-flop")
        XCTAssertNil(zone.update(progress: 0.95))
        XCTAssertEqual(zone.update(progress: 0.87), false)
        XCTAssertFalse(zone.isAtEnd)
    }

    func testNativeAndPageSignalsAgreeSoTheFlagChangesOncePerCrossing() {
        var zone = ReaderEndZone()
        var changes: [Bool] = []
        // Native scroll tick, then the page's debounced message for the same position, repeated.
        for p in [0.85, 0.91, 0.91, 0.92, 0.92, 0.93, 0.93] {
            if let c = zone.update(progress: p) { changes.append(c) }   // native
            if let c = zone.update(progress: p) { changes.append(c) }   // page
        }
        XCTAssertEqual(changes, [true])
    }

    func testShortArticleFitsCountsAsEndOnce() {
        var zone = ReaderEndZone()
        XCTAssertEqual(zone.contentFits(), true)
        XCTAssertNil(zone.contentFits())
        XCTAssertNil(zone.update(progress: 0.95))
    }

    // MARK: - Rate gate (widget reload)

    func testRateGateAllowsFirstThenWaitsForTheInterval() {
        var gate = ReaderRateGate(minInterval: 30)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(gate.delay(now: t0), 0)
        gate.markFired(now: t0)
        XCTAssertEqual(gate.delay(now: t0.addingTimeInterval(10)), 20, accuracy: 0.001)
        XCTAssertEqual(gate.delay(now: t0.addingTimeInterval(30)), 0)
        XCTAssertEqual(gate.delay(now: t0.addingTimeInterval(-5)), 0, "clock moved back must not freeze")
    }

    // MARK: - Progress writes across a simulated end-of-article scroll

    func testEndZoneScrollBurstWritesProgressAtBoundedRate() async throws {
        let url = URL(string: "https://example.com/perf-burst-\(UUID().uuidString)")!
        let vm = ReaderViewModel(url: url, title: "Burst", statsRecorder: .isolatedForTests())
        vm.progressPersistInterval = .milliseconds(300)
        vm.loadInitialState()
        let base = vm.persistCount

        // 60 ticks past 90% with a finished-gesture ("scrollend") report each time.
        for i in 0..<60 {
            vm.updateScrollProgress(0.90 + Double(i) * 0.0015, immediate: true)
        }
        XCTAssertEqual(vm.persistCount - base, 0, "mid-article finished gestures coalesce, none writes immediately")

        // Reaching the end persists once; repeated end reports are no-ops.
        for _ in 0..<20 { vm.updateScrollProgress(1, immediate: true) }
        XCTAssertEqual(vm.persistCount - base, 1)

        // Leaving flushes without rewriting the unchanged value.
        vm.flushPendingProgress()
        XCTAssertEqual(vm.persistCount - base, 1)
        XCTAssertEqual(ReaderReadingProgress.shared.progress(for: url), 1, accuracy: 0.001)
    }

    func testContinuousScrollWritesOncePerIntervalNotPerTick() async throws {
        let url = URL(string: "https://example.com/perf-tick-\(UUID().uuidString)")!
        let vm = ReaderViewModel(url: url, title: "Tick", statsRecorder: .isolatedForTests())
        vm.progressPersistInterval = .milliseconds(200)
        vm.loadInitialState()
        let base = vm.persistCount

        for i in 1...100 { vm.updateScrollProgress(Double(i) * 0.005) }
        XCTAssertEqual(vm.persistCount - base, 0)
        await vm.waitForPendingPersist()
        XCTAssertEqual(vm.persistCount - base, 1)
    }

    // MARK: - Stop-start scroll: nothing app-wide re-renders, no main-thread block over a frame

    /// Scroll stop used to announce three app-wide stores on main, which re-rendered the Read
    /// feed and rebuilt the widget snapshot under the open reader (45-90 ms per stop on the 16e).
    func testStopStartScrollKeepsMainUnderAFrameAndAnnouncesOnlyOnClose() async throws {
        let url = URL(string: "https://example.com/perf-stopstart-\(UUID().uuidString)")!
        LastOpenedStore.shared.recordOpened(url: url, title: "Stop start")
        defer { LastOpenedStore.shared.remove(url: url) }
        let vm = ReaderViewModel(url: url, title: "Stop start", statsRecorder: .isolatedForTests())
        vm.progressPersistInterval = .milliseconds(20)
        vm.loadInitialState()

        var announcements = 0
        var bag = Set<AnyCancellable>()
        ReaderReadingProgress.shared.objectWillChange.sink { announcements += 1 }.store(in: &bag)
        LastOpenedStore.shared.objectWillChange.sink { _ in announcements += 1 }.store(in: &bag)
        SavedOnIPhoneStore.shared.objectWillChange.sink { _ in announcements += 1 }.store(in: &bag)
        ReaderReadCounts.shared.objectWillChange.sink { _ in announcements += 1 }.store(in: &bag)

        let clock = ContinuousClock()
        var worst = Duration.zero
        func timed(_ work: () -> Void) {
            let elapsed = clock.measure(work)
            worst = max(worst, elapsed)
        }
        var progress = 0.0
        for _ in 0..<10 {                       // ten flicks, each ending in a stop
            for _ in 0..<30 {
                progress += 0.002
                timed { vm.updateScrollProgress(progress) }
            }
            timed { vm.updateScrollProgress(progress, immediate: true) }   // scrollend
            await vm.waitForPendingPersist()   // the throttled save lands at the stop
        }
        timed { vm.updateScrollProgress(1, immediate: true) }   // reaching the end (finished read)
        progress = 1
        XCTAssertGreaterThan(vm.persistCount, 0, "the stops did save")
        XCTAssertEqual(announcements, 0, "saves while reading must not re-render screens under the reader")
        XCTAssertLessThan(worst, .milliseconds(16), "a scroll tick or stop blocked main for more than a frame")

        timed { vm.flushPendingProgress() }
        XCTAssertGreaterThan(announcements, 0, "closing the reader tells the feed once")
        XCTAssertLessThan(worst, .milliseconds(16))
        XCTAssertEqual(ReaderReadingProgress.shared.progress(for: url), progress, accuracy: 0.001)
    }

    func testBackgroundDefaultsWriterKeepsOnlyTheLatestSnapshot() {
        let suite = "perf-writer-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let writer = BackgroundDefaultsWriter<[Int]>(key: "k", defaults: defaults)
        for i in 0..<500 { writer.save([i]) }
        writer.drain()
        let stored = try? JSONDecoder().decode([Int].self, from: defaults.data(forKey: "k") ?? Data())
        XCTAssertEqual(stored, [499])
    }
}
