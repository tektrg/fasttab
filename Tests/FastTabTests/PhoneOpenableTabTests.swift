import Foundation
import Testing
import CloudKit
@testable import FastTab
import FastTabSync

struct PhoneOpenableTabTests {
    @Test(arguments: ["https://example.com", "http://a.b/c?d=1", "HTTPS://Example.com/x"])
    func webPagesAreOpenable(_ url: String) {
        #expect(SyncedTab.isOpenableOnPhone(url: url))
    }

    @Test(arguments: [
        "file:///Users/me/Documents/", "", "about:blank", "chrome://settings",
        "edge://newtab", "safari-resource:/x", "finder://", "/Users/me", "https://",
        "javascript:void(0)", "x-apple.systempreferences:foo",
    ])
    func nonWebSourcesAreNotOpenable(_ url: String) {
        #expect(!SyncedTab.isOpenableOnPhone(url: url))
    }

    private func tab(_ browser: String, _ url: String, _ i: Int) -> BrowserSearchResult {
        BrowserSearchResult(title: "t\(i)", url: url, browserName: browser, type: .tab,
                            timestamp: Date(), windowIndex: 1, tabIndex: i)
    }

    @Test func macNeverPublishesFinderOrFileTabs() {
        var state = LiveTabPublishState(deviceID: "mac", publishedTabRecordIDs: [])
        let plan = state.planPublish([
            tab("Safari", "https://example.com", 1),
            tab("Finder", "file:///Users/me/Downloads/", 2),
            tab("Google Chrome", "chrome://settings", 3),
        ], unreadableBrowsers: [])
        #expect(plan?.tabsToSave.map(\.url) == ["https://example.com"])
    }

    @Test func oldFinderRecordsAreDeletedOnNextPublish() {
        let finder = tab("Finder", "file:///Users/me/", 1)
        let oldID = SyncService.tabRecordIDs(from: [finder], deviceID: "mac")
        var state = LiveTabPublishState(deviceID: "mac", publishedTabRecordIDs: oldID)
        let plan = state.planPublish([tab("Safari", "https://example.com", 2), finder], unreadableBrowsers: [])
        #expect(plan.map { Set($0.recordIDsToDelete) } == oldID)
    }

    @Test func reconcileSweepsStrandedFinderRecordsEvenWithoutLedger() {
        let finder = tab("Finder", "file:///Users/me/", 1)
        let finderID = SyncService.tabRecordIDs(from: [finder], deviceID: "mac").first!
        var snapshot = AuthoritativeLiveTabSnapshot()
        snapshot.applyAllBackends([tab("Safari", "https://example.com", 2), finder])
        var state = LiveTabPublishState(deviceID: "mac", publishedTabRecordIDs: [])
        let plan = state.planReconcile(
            serverTabRecords: [.init(recordID: finderID, browserName: "Finder")],
            snapshot: snapshot, ghostTabs: [], isPendingSave: { _ in false })
        #expect(plan.orphanRecordIDs == [finderID])
    }
}
