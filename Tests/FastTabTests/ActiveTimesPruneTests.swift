import Foundation
import Testing
@testable import FastTab

@MainActor
struct ActiveTimesPruneTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func dropsEntriesOlderThanThirtyDays() {
        let times = ["old": now.addingTimeInterval(-31 * 86400), "new": now.addingTimeInterval(-60)]
        #expect(Array(BrowserTabService.pruneActiveTimes(times, now: now).keys) == ["new"])
    }

    @Test func capsToNewestEntries() {
        var times: [String: Date] = [:]
        for i in 0..<5000 { times["k\(i)"] = now.addingTimeInterval(-Double(i)) }
        let pruned = BrowserTabService.pruneActiveTimes(times, now: now)
        #expect(pruned.count == BrowserTabService.activeTimesMaxCount)
        #expect(pruned["k0"] != nil)
        #expect(pruned["k4999"] == nil)
    }
}
