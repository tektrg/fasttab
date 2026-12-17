import XCTest
import FastTabSync

/// Stands in for CKSyncEngine's private "inside a delegate callback" task-local.
private enum EngineCallback {
    @TaskLocal static var active = false
}

private final class Probe: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    private var _sawCallbackMarker = false
    func record() {
        lock.lock(); defer { lock.unlock() }
        _calls += 1
        if EngineCallback.active { _sawCallbackMarker = true }
    }
    var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }
    var sawCallbackMarker: Bool { lock.lock(); defer { lock.unlock() }; return _sawCallbackMarker }
}

@MainActor
final class SyncEngineCallGateTests: XCTestCase {
    /// The build 9 crash path: account-change event → `Task { }` in handleEvent →
    /// `fetchLatestChanges()` → another `Task { }` → fetch. Both plain tasks inherit the
    /// engine's marker; the engine call must not.
    func testAccountChangeFetchRunsOutsideTheEngineCallback() async {
        let gate = SyncEngineCallGate()
        let probe = Probe()
        let done = expectation(description: "fetch ran")

        EngineCallback.$active.withValue(true) {
            Task { @MainActor in                       // handleEvent's task
                XCTAssertTrue(EngineCallback.active, "plain Task inherits the marker")
                Task { @MainActor in                   // fetchLatestChanges' task
                    _ = await gate.run { probe.record() }
                    done.fulfill()
                }
            }
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(probe.calls, 1)
        XCTAssertFalse(probe.sawCallbackMarker, "engine was called from inside its own callback")
    }

    func testDetachedHelperDropsTheMarker() async {
        let probe = Probe()
        await EngineCallback.$active.withValue(true) {
            _ = await SyncEngineCallGate.detached { probe.record() }
        }
        XCTAssertFalse(probe.sawCallbackMarker)
    }

    /// Requests during a running call coalesce into exactly one trailing round.
    func testOverlappingRequestsCoalesceIntoOneTrailingRound() async {
        let gate = SyncEngineCallGate()
        let probe = Probe()
        let release = AsyncStream<Void>.makeStream()
        let firstStarted = expectation(description: "first call started")
        nonisolated(unsafe) var iterator = release.stream.makeAsyncIterator()

        let first = Task { @MainActor in
            await gate.run {
                probe.record()
                if probe.calls == 1 {
                    firstStarted.fulfill()
                    _ = await iterator.next()
                }
            }
        }
        await fulfillment(of: [firstStarted], timeout: 5)
        let joiners = (0..<3).map { _ in Task { @MainActor in await gate.run { probe.record() } } }
        for _ in 0..<20 { await Task.yield() }
        release.continuation.yield()

        _ = await first.value
        for joiner in joiners { _ = await joiner.value }
        XCTAssertEqual(probe.calls, 2, "one running call plus one trailing round, not one per request")

        _ = await gate.run { probe.record() }
        XCTAssertEqual(probe.calls, 3, "gate is free again after the rounds finish")
    }

    func testFailureIsReturnedNotSwallowed() async {
        struct Boom: Error {}
        let result = await SyncEngineCallGate().run { throw Boom() }
        if case .success = result { XCTFail("expected failure") }
    }
}
