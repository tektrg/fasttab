import XCTest

/// Bookmarks tab on the demo library: long-press a bookmark's drag handle,
/// drag it onto a folder, and the bookmark lands in that folder (the demo Mac
/// applies the move).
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
        let handle = app.descendants(matching: .any)["bookmark-drag-Do Things that Don't Scale"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        print("[uitest] handle frame \(handle.frame) research frame \(research.frame)")

        // Long press on the handle lifts the row; slow move, hold over Research, release.
        let from = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = research.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        from.press(forDuration: 1.2, thenDragTo: to, withVelocity: 150, thenHoldForDuration: 1.0)

        let moved = NSPredicate(format: "value == '2'")
        let result = XCTWaiter.wait(for: [expectation(for: moved, evaluatedWith: research)], timeout: 5)
        if result != .completed {
            print("[uitest] research value \(String(describing: research.value)) startups value \(String(describing: startups.value))")
            print("[uitest] drag steps: " + app.descendants(matching: .any)["bookmark-drag-debug"].firstMatch.label)
            print("[uitest] tree " + app.debugDescription.replacingOccurrences(of: "\n", with: " | "))
        }
        XCTAssertEqual(result, .completed, "Research should hold 2 bookmarks after the drop")
        XCTAssertEqual(startups.value as? String, "1")
    }
}
