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

/// Finder/file:// tabs an older Mac build put in iCloud never show on the phone.
@MainActor
final class LocalCacheNonOpenableTabTests: XCTestCase {
    func testFinderTabFromSyncIsDroppedAndOldCacheEntryRemoved() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("finder-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let cache = LocalCache(customFileURL: file)
        await cache.waitUntilLoaded()
        cache.updateTab(SyncedTab(id: "web", deviceID: "mac", browserName: "Safari", title: "W", url: "https://example.com"))
        cache.updateTab(SyncedTab(id: "finder", deviceID: "mac", browserName: "Finder", title: "Downloads", url: "file:///Users/me/Downloads/"))
        XCTAssertEqual(cache.state.tabs.map(\.id), ["web"])
    }

    func testOldCacheFileWithFinderTabsLoadsWithoutThem() throws {
        let json = """
        {"tabs":[{"id":"f","deviceID":"mac","browserName":"Finder","title":"Docs","url":"file:///Users/me/","timestamp":0,"isAudible":false,"isMuted":false,"isPinned":false,"isDiscarded":false},
                 {"id":"w","deviceID":"mac","browserName":"Safari","title":"W","url":"https://example.com","timestamp":0,"isAudible":false,"isMuted":false,"isPinned":false,"isDiscarded":false}]}
        """
        let state = try JSONDecoder().decode(CachedSyncState.self, from: Data(json.utf8))
        XCTAssertEqual(state.tabs.map(\.id), ["w"])
    }
}
