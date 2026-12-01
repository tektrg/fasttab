import Foundation
import Testing
@testable import FastTab

/// Early per-browser streaming (`onBackendFinished`): only non-empty readable
/// reads that are not the last to finish are streamed.
struct LiveTabReaderStreamTests {
    private func tab(_ title: String) -> BrowserSearchResult {
        BrowserSearchResult(
            title: title, url: "https://\(title).example", browserName: "Safari",
            type: .tab, timestamp: Date(), windowIndex: 1, tabIndex: 1
        )
    }

    @Test func readableNonEmptyEarlyResultIsStreamed() {
        #expect(LiveTabReader.shouldStreamBackendResult(.fetched([tab("a")]), finishedCount: 1, backendCount: 3))
    }

    @Test func emptyResultIsNotStreamed() {
        #expect(!LiveTabReader.shouldStreamBackendResult(.fetched([]), finishedCount: 1, backendCount: 3))
    }

    @Test func unreadableResultIsNotStreamed() {
        #expect(!LiveTabReader.shouldStreamBackendResult(.unreadable, finishedCount: 1, backendCount: 3))
    }

    @Test func lastBrowserToFinishIsNotStreamed() {
        #expect(!LiveTabReader.shouldStreamBackendResult(.fetched([tab("a")]), finishedCount: 3, backendCount: 3))
    }

    @Test func parallelReadStreamsOnlyNonEmptyReadableBrowsersAndNotTheLast() async {
        let readable = FakeBrowserBackend("Readable", tabs: [FakeTab(url: "https://r.example/", title: "R", tabID: 1)], servesTabIDs: true)
        let readable2 = FakeBrowserBackend("Readable2", tabs: [FakeTab(url: "https://r2.example/", title: "R2", tabID: 2)], servesTabIDs: true)
        let empty = FakeBrowserBackend("Empty", tabs: [], servesTabIDs: true)
        let unreadable = FakeBrowserBackend("Unreadable", tabs: [FakeTab(url: "https://u.example/", title: "U", tabID: 3)], servesTabIDs: true)
        unreadable.readBehavior = .unreadable

        actor Recorder { var names: [String] = []; func add(_ n: String) { names.append(n) } }
        let recorder = Recorder()
        var activeTimes: [String: Date] = [:]
        var audible: [String: Date] = [:]
        let result = await LiveTabReader.fetchLiveTabOutcomesParallel(
            backends: [readable, empty, unreadable, readable2],
            fetchStart: Date(), baseline: [:], activeTimes: &activeTimes,
            currentFlowSourceAppBundleIdentifier: nil, lastAudibleSeenAt: &audible,
            onBackendFinished: { name, tabs in
                #expect(!tabs.isEmpty)
                await recorder.add(name)
            }
        )
        let streamed = await recorder.names
        #expect(!streamed.contains("Empty"))
        #expect(!streamed.contains("Unreadable"))
        #expect(Set(streamed).isSubset(of: ["Readable", "Readable2"]))
        #expect(streamed.count >= 1)  // at most one of the two readable ones finishes last
        #expect(result.unreadableBrowsers == ["Unreadable"])
        #expect(Set(result.tabs.map(\.url)) == ["https://r.example/", "https://r2.example/"])
    }
}
