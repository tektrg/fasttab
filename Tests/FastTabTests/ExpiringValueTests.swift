import Foundation
import Testing
@testable import FastTab

@Suite struct ExpiringValueTests {
    @Test func loadsOnceWithinTheTTLThenAgain() {
        var cache = ExpiringValue<Int>(ttl: 30)
        var loads = 0
        let t0 = Date(timeIntervalSince1970: 1_000)
        func load() -> Int { loads += 1; return loads }
        #expect(cache.value(now: t0, load: load) == 1)
        #expect(cache.value(now: t0.addingTimeInterval(29), load: load) == 1)
        #expect(loads == 1)
        #expect(cache.value(now: t0.addingTimeInterval(30), load: load) == 2)
        #expect(loads == 2)
    }

    @Test func aClockGoingBackwardsStillReusesNothingStale() {
        var cache = ExpiringValue<Int>(ttl: 30)
        var loads = 0
        let t0 = Date(timeIntervalSince1970: 1_000)
        _ = cache.value(now: t0) { loads += 1; return loads }
        // Earlier than stored: negative age is < ttl, so it is reused (cheap and harmless).
        #expect(cache.value(now: t0.addingTimeInterval(-5)) { loads += 1; return loads } == 1)
    }
}
