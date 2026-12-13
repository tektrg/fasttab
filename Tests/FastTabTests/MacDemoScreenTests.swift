import Testing
@testable import FastTab

/// `-FastTabDemoScreen <name>`: opens one screen at launch, demo mode only.
struct MacDemoScreenTests {
    @Test func parsesEveryScreenInDemoMode() {
        for screen in MacDemoScreen.allCases {
            #expect(MacDemoScreen.parse(arguments: ["FastTab", "-FastTabDemoScreen", screen.rawValue], demoEnabled: true) == screen)
        }
        #expect(MacDemoScreen.parse(arguments: ["FastTab", "-FastTabDemoScreen", " Bookmarks "], demoEnabled: true) == .bookmarks)
    }

    @Test func ignoredOutsideDemoMode() {
        #expect(MacDemoScreen.parse(arguments: ["FastTab", "-FastTabDemoScreen", "history"], demoEnabled: false) == nil)
    }

    @Test func missingOrUnknownValueIsNil() {
        #expect(MacDemoScreen.parse(arguments: ["FastTab", "-FastTabDemoScreen"], demoEnabled: true) == nil)
        #expect(MacDemoScreen.parse(arguments: ["FastTab", "-FastTabDemoScreen", "nope"], demoEnabled: true) == nil)
        #expect(MacDemoScreen.parse(arguments: ["FastTab"], demoEnabled: true) == nil)
    }

    @Test func settingsScreensMapToPanes() {
        #expect(MacDemoScreen.highlights.settingsTab == .highlights)
        #expect(MacDemoScreen.settings.settingsTab == .general)
        #expect(MacDemoScreen.bookmarks.settingsTab == nil)
    }

    @Test func offInTestProcess() {
        #expect(MacDemoScreen.atLaunch == nil)
    }
}
