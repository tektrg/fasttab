import XCTest
import FastTabSync
@testable import FastTabMobile

/// Demo mode: a bookmark move (row menu) rewrites only that bookmark's folder.
final class DemoBookmarkMoveTests: XCTestCase {
    private let blobs = [
        SyncedBookmarkBlob(deviceID: "mac", browserName: "Chrome", profileName: "Default", bookmarks: [
            SyncedBookmarkItem(id: "a", title: "A", url: "https://a.example", folderPath: "Bar/Startups"),
            SyncedBookmarkItem(id: "b", title: "B", url: "https://b.example", folderPath: "Bar/Research")
        ]),
        SyncedBookmarkBlob(deviceID: "mac", browserName: "Safari", profileName: "Default", bookmarks: [
            SyncedBookmarkItem(id: "a", title: "S", url: "https://s.example", folderPath: "Bar/Startups")
        ])
    ]

    func testMoveRewritesOnlyThatBookmarkInItsOwnBlob() {
        let moved = DemoBookmarkMove.blobs(blobs, moving: "a", inBlob: "mac|Chrome|Default", to: ["Bar", "Research"])
        XCTAssertEqual(moved[0].bookmarks.map(\.folderPath), ["Bar/Research", "Bar/Research"])
        XCTAssertEqual(moved[1].bookmarks, blobs[1].bookmarks, "same id in another browser stays put")
    }

    func testMoveToTopLevelClearsFolder() {
        let moved = DemoBookmarkMove.blobs(blobs, moving: "b", inBlob: "mac|Chrome|Default", to: [])
        XCTAssertNil(moved[0].bookmarks[1].folderPath)
    }
}
