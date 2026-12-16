import XCTest

/// Bookmarks tab on the demo library: long-press a bookmark, drag it onto a
/// folder, and the bookmark lands in that folder (demo Mac applies the move).
final class BookmarkDragToFolderUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testDraggingBookmarkOntoFolderMovesIt() {
        let app = XCUIApplication()
        app.launchArguments = ["-FastTabAppStoreDemo", "YES", "-FastTabDemoScreen", "bookmarks"]
        app.launch()

        let startups = app.descendants(matching: .any)["bookmark-folder-Startups"].firstMatch
        let research = app.descendants(matching: .any)["bookmark-folder-Research"].firstMatch
        XCTAssertTrue(startups.waitForExistence(timeout: 15))
        XCTAssertEqual(startups.value as? String, "2")
        XCTAssertEqual(research.value as? String, "1")

        startups.tap()
        let bookmark = app.descendants(matching: .any)["bookmark-row-Do Things that Don't Scale"].firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5))

        // Long press (context menu comes up), then move: iOS lifts the drag.
        bookmark.press(forDuration: 1.0, thenDragTo: research,
                       withVelocity: .slow, thenHoldForDuration: 1.0)

        let moved = NSPredicate(format: "value == '2'")
        expectation(for: moved, evaluatedWith: research)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(startups.value as? String, "1")
    }
}
