import XCTest

/// Walks the whole first-run guide on both paths to the last (Premium) screen, opens the
/// paywall there and leaves with "Maybe later". App Review crashed on that screen in build 14
/// (missing account session); a crash ends the app and fails these taps.
final class OnboardingWalkUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launchGuide() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-FastTabShowGuide", "YES"]
        app.launch()
        return app
    }

    private func tap(_ app: XCUIApplication, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no '\(label)' button", file: file, line: line)
        button.tap()
        print("[uitest] tapped \(label)")
    }

    private func finishOnPremium(_ app: XCUIApplication) {
        let later = app.buttons["Maybe later"].firstMatch
        XCTAssertTrue(later.waitForExistence(timeout: 10), "Premium screen not reached")
        let start = app.buttons.matching(NSPredicate(format: "label IN %@", ["Start free trial", "See Premium"])).firstMatch
        XCTAssertTrue(start.exists, "Premium start button missing")
        start.tap()
        print("[uitest] opened paywall")
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground, "app died opening the paywall")
        app.swipeDown(velocity: .fast)  // close the paywall sheet
        sleep(1)
        if !later.isHittable { app.swipeDown(velocity: .fast); sleep(1) }
        later.tap()
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground, "app died leaving the guide")
        XCTAssertFalse(app.buttons["Maybe later"].exists, "guide still showing")
    }

    func testReaderOnlyPathReachesPremium() {
        let app = launchGuide()
        tap(app, "Continue")       // fork → reader-only
        tap(app, "Continue")       // save first link
        tap(app, "Continue")       // try reader
        tap(app, "Continue")       // done
        finishOnPremium(app)
    }

    func testMacPathReachesPremium() {
        let app = launchGuide()
        tap(app, "Have FastTab on your Mac?")
        tap(app, "Get started")    // welcome
        tap(app, "Continue")       // connect Mac
        tap(app, "Continue")       // try reader
        tap(app, "Continue")       // send to Mac
        tap(app, "Continue")       // done
        finishOnPremium(app)
    }
}
