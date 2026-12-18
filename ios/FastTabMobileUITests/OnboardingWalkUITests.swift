import XCTest

/// Walks the whole first-run guide on both paths to the last (Premium) screen, opens the
/// paywall there and leaves with "Maybe later". App Review crashed on that screen in build 14
/// (missing account session). Each step waits for the next screen's title, so a tap never lands
/// on a screen that is still sliding out; a crash shows as app.state != runningForeground.
final class OnboardingWalkUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private var app: XCUIApplication!

    private func launchGuide() {
        app = XCUIApplication()
        app.launchArguments = ["-FastTabShowGuide", "YES"]
        app.launch()
    }

    private func dump(_ why: String) {
        print("[uitest] \(why); app.state=\(app.state.rawValue)")
        print("[uitest] tree " + app.debugDescription.replacingOccurrences(of: "\n", with: " | ").prefix(6000))
    }

    /// Waits for a screen whose title contains `title`.
    private func expectScreen(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        if !text.waitForExistence(timeout: 10) { dump("no screen '\(title)'") }
        XCTAssertTrue(text.exists, "screen '\(title)' not shown (app.state=\(app.state.rawValue))", file: file, line: line)
        print("[uitest] on screen \(title)")
    }

    private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10) && button.isHittable, "no '\(label)' button", file: file, line: line)
        button.tap()
        print("[uitest] tapped \(label)")
    }

    private func finishOnPremium() {
        let later = app.buttons["Maybe later"].firstMatch
        if !later.waitForExistence(timeout: 10) { dump("Premium screen not reached") }
        XCTAssertTrue(later.exists, "Premium screen not reached (app.state=\(app.state.rawValue))")
        let start = app.buttons.matching(NSPredicate(format: "label IN %@", ["Start free trial", "See Premium"])).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10), "Premium start button missing")
        start.tap()
        print("[uitest] opened paywall")
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "app died opening the paywall")
        app.swipeDown(velocity: .fast)  // close the paywall sheet
        sleep(2)
        if !later.isHittable { app.swipeDown(velocity: .fast); sleep(2) }
        XCTAssertTrue(later.isHittable, "paywall did not close")
        later.tap()
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground, "app died leaving the guide")
        XCTAssertFalse(app.buttons["Maybe later"].exists, "guide still showing")
        print("[uitest] guide finished, app running")
    }

    func testReaderOnlyPathReachesPremium() {
        launchGuide()
        expectScreen("Welcome to your reading journey"); tap("Continue")
        expectScreen("Save links to read later"); tap("Continue")
        expectScreen("Read without the clutter"); tap("Continue")
        expectScreen("You're set"); tap("Continue")
        finishOnPremium()
    }

    func testMacPathReachesPremium() {
        launchGuide()
        expectScreen("Welcome to your reading journey"); tap("Have FastTab on your Mac?")
        expectScreen("Your Mac's tabs, in your pocket"); tap("Get started")
        // No Mac on the simulator: Continue stays disabled; App Review takes this way out.
        expectScreen("Connect your Mac")
        let without = app.buttons["Continue without a Mac"].firstMatch
        if !without.waitForExistence(timeout: 30) { dump("no 'Continue without a Mac'") }
        tap("Continue without a Mac")
        expectScreen("Save links to read later"); tap("Continue")
        expectScreen("Read without the clutter"); tap("Continue")
        expectScreen("You're set"); tap("Continue")
        finishOnPremium()
    }
}
