import XCTest
import FastTabSync
@testable import FastTabMobile

/// The cache file is read off main (UI-never-waits); writes made before it lands must survive it.
@MainActor
final class LocalCacheLoadingTests: XCTestCase {
    private var file: URL!

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("load-cache-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: file)
    }

    private func tab(_ id: String, _ title: String) -> SyncedTab {
        SyncedTab(id: id, deviceID: "mac", browserName: "Safari", title: title, url: "https://example.com/\(id)")
    }

    private func seedDisk() async {
        let seed = LocalCache(customFileURL: file)
        await seed.waitUntilLoaded()
        seed.updateTab(tab("old", "Old"))
        seed.updateTab(tab("both", "Disk"))
        seed.saveToDisk()
    }

    func testDiskCopyLoadsWithoutBlockingInit() async {
        await seedDisk()
        let cache = LocalCache(customFileURL: file)
        await cache.waitUntilLoaded()
        XCTAssertEqual(Set(cache.state.tabs.map(\.id)), ["old", "both"])
    }

    func testWritesBeforeTheLoadLandAreReplayedOnTopOfTheDiskCopy() async {
        await seedDisk()
        let cache = LocalCache(customFileURL: file)
        cache.updateTab(tab("new", "New"))       // a sync tick that beat the disk read
        cache.updateTab(tab("both", "Synced"))   // newer than the disk copy: must win
        XCTAssertEqual(cache.state.tabs.map(\.id), ["new", "both"], "optimistic: visible at once")
        await cache.waitUntilLoaded()
        XCTAssertEqual(Set(cache.state.tabs.map(\.id)), ["old", "both", "new"])
        XCTAssertEqual(cache.state.tabs.first { $0.id == "both" }?.title, "Synced")
    }

    func testAnEarlySaveNeverClobbersTheFileWithAPartialState() async {
        await seedDisk()
        let cache = LocalCache(customFileURL: file)
        cache.updateTab(tab("new", "New"))
        cache.saveToDisk()                       // before the load landed: deferred
        await cache.waitUntilLoaded()
        cache.flushPendingSave()
        let reloaded = LocalCache(customFileURL: file)
        await reloaded.waitUntilLoaded()
        XCTAssertEqual(Set(reloaded.state.tabs.map(\.id)), ["old", "both", "new"])
    }
}
