import XCTest
import FastTabSync
@testable import FastTabMobile

/// Drag a bookmark row onto a folder row: which drops become a move, and the
/// demo Mac's local rewrite of the moved bookmark.
final class BookmarkDropPlannerTests: XCTestCase {
    /// Chrome: Bar/Startups -> "A", Bar/Research -> "B", "C" in Bar
    /// Safari: Bar/Research -> "S"
    /// Edge (other Mac): Travel -> "E"
    private let blobs = [
        SyncedBookmarkBlob(deviceID: "mac", browserName: "Chrome", profileName: "Default", bookmarks: [
            SyncedBookmarkItem(id: "a", title: "A", url: "https://a.example", folderPath: "Bar/Startups"),
            SyncedBookmarkItem(id: "b", title: "B", url: "https://b.example", folderPath: "Bar/Research"),
            SyncedBookmarkItem(id: "c", title: "C", url: "https://c.example", folderPath: "Bar"),
            SyncedBookmarkItem(id: "u", title: "U", url: "https://u.example", folderPath: nil)
        ]),
        SyncedBookmarkBlob(deviceID: "mac", browserName: "Safari", profileName: "Default", bookmarks: [
            SyncedBookmarkItem(id: "s", title: "S", url: "https://s.example", folderPath: "Bar/Research")
        ]),
        SyncedBookmarkBlob(deviceID: "mac2", browserName: "Edge", profileName: "Default", bookmarks: [
            SyncedBookmarkItem(id: "e", title: "E", url: "https://e.example", folderPath: "Travel")
        ])
    ]

    private var tree: [BookmarkTreeNode] { BookmarkTreeBuilder.buildTree(from: blobs) }

    private func find(_ nodes: [BookmarkTreeNode], _ test: (BookmarkTreeNode) -> Bool) -> BookmarkTreeNode? {
        for node in nodes {
            if test(node) { return node }
            if let hit = find(node.children ?? [], test) { return hit }
        }
        return nil
    }
    private func bookmark(_ id: String) -> BookmarkTreeNode { find(tree) { $0.bookmarkItem?.id == id }! }
    private func folder(_ id: String) -> BookmarkTreeNode { find(tree) { $0.id == id }! }

    func testDropOnOtherFolderMovesIntoThatFolderInTheBookmarksOwnProfile() {
        XCTAssertEqual(
            BookmarkDropPlanner.plan(dragging: bookmark("a"), onto: folder("folder_Bar/Research")),
            .move(BookmarkMoveDestination(browserName: "Chrome", profileName: "Default", folderPath: ["Bar", "Research"]))
        )
    }

    func testDropOnParentFolderIsAllowed() {
        XCTAssertEqual(
            BookmarkDropPlanner.plan(dragging: bookmark("a"), onto: folder("folder_Bar")),
            .move(BookmarkMoveDestination(browserName: "Chrome", profileName: "Default", folderPath: ["Bar"]))
        )
    }

    func testDropOnCurrentFolderIsRejected() {
        XCTAssertEqual(BookmarkDropPlanner.plan(dragging: bookmark("b"), onto: folder("folder_Bar/Research")), .rejected(.alreadyThere))
        XCTAssertEqual(BookmarkDropPlanner.plan(dragging: bookmark("c"), onto: folder("folder_Bar")), .rejected(.alreadyThere))
    }

    func testSafariBookmarkCannotBeDragged() {
        XCTAssertEqual(BookmarkDropPlanner.plan(dragging: bookmark("s"), onto: folder("folder_Bar/Startups")), .rejected(.readOnly))
        XCTAssertFalse(BookmarkDropPlanner.canDrag(bookmark("s")))
        XCTAssertTrue(BookmarkDropPlanner.canDrag(bookmark("a")))
        XCTAssertFalse(BookmarkDropPlanner.canDrag(folder("folder_Bar")))
    }

    func testFolderOnlyInAnotherMacOrProfileIsRejected() {
        XCTAssertEqual(BookmarkDropPlanner.plan(dragging: bookmark("a"), onto: folder("folder_Travel")), .rejected(.notInSameProfile))
    }

    func testSyntheticOtherBookmarksGroupIsNotADropTarget() {
        XCTAssertEqual(BookmarkDropPlanner.plan(dragging: bookmark("a"), onto: folder("folder_$synthetic/unfiled")), .rejected(.notAFolder))
    }

    func testDropOnBookmarkRowIsRejected() {
        XCTAssertEqual(BookmarkDropPlanner.plan(dragging: bookmark("a"), onto: bookmark("b")), .rejected(.notAFolder))
    }

    func testDropOnItselfIsRejected() {
        XCTAssertEqual(BookmarkDropPlanner.plan(dragging: bookmark("a"), onto: bookmark("a")), .rejected(.notAFolder))
    }

    func testDemoMoveRewritesOnlyThatBookmarksFolderInItsBlob() {
        let moved = BookmarkDropPlanner.blobs(blobs, moving: "a", inBlob: "mac|Chrome|Default", to: ["Bar", "Research"])
        let chrome = moved.first { $0.browserName == "Chrome" }!
        XCTAssertEqual(chrome.bookmarks.first { $0.id == "a" }?.folderPath, "Bar/Research")
        XCTAssertEqual(chrome.bookmarks.first { $0.id == "b" }?.folderPath, "Bar/Research")
        XCTAssertEqual(moved.first { $0.browserName == "Safari" }?.bookmarks, blobs[1].bookmarks)
        let research = folder("folder_Bar/Research")
        XCTAssertEqual(research.totalCount, 2)
        let after = BookmarkTreeBuilder.buildTree(from: moved)
        XCTAssertEqual(find(after) { $0.id == "folder_Bar/Research" }?.totalCount, 3)
    }
}
