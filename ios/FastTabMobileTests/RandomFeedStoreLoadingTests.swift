import XCTest
@testable import FastTabMobile

/// Shuffle's skip/hide files are read off main (UI-never-waits); a tap before the read lands is kept.
@MainActor
final class RandomFeedStoreLoadingTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("RandomFeedStoreLoading-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    func testSkipBeforeTheLoadMergesWithTodaysFile() async {
        let url = dir.appendingPathComponent("skips.json")
        let first = RandomFeedSkipStore(customFileURL: url)
        await first.waitUntilLoaded()
        first.skip("a")

        let store = RandomFeedSkipStore(customFileURL: url)
        store.skip("b")
        XCTAssertTrue(store.isSkipped("b"), "optimistic: visible at once")
        await store.waitUntilLoaded()
        XCTAssertTrue(store.isSkipped("a"))
        XCTAssertTrue(store.isSkipped("b"))

        let reread = RandomFeedSkipStore(customFileURL: url)
        await reread.waitUntilLoaded()
        XCTAssertTrue(reread.isSkipped("a") && reread.isSkipped("b"), "the early skip reached the file")
    }

    func testResetBeforeTheLoadDropsTheFilesSkips() async {
        let url = dir.appendingPathComponent("skips.json")
        let first = RandomFeedSkipStore(customFileURL: url)
        await first.waitUntilLoaded()
        first.skip("a")

        let store = RandomFeedSkipStore(customFileURL: url)
        store.resetToday()
        await store.waitUntilLoaded()
        XCTAssertFalse(store.isSkipped("a"))
    }

    func testHideBeforeTheLoadMergesWithTheFile() async {
        let url = dir.appendingPathComponent("hidden.json")
        let first = RandomFeedHiddenStore(customFileURL: url)
        await first.waitUntilLoaded()
        first.hide(url: URL(string: "https://a.example")!)

        let store = RandomFeedHiddenStore(customFileURL: url)
        store.hide(url: URL(string: "https://b.example")!)
        await store.waitUntilLoaded()
        XCTAssertTrue(store.isHidden(url: URL(string: "https://a.example")!))
        XCTAssertTrue(store.isHidden(url: URL(string: "https://b.example")!))
    }
}
