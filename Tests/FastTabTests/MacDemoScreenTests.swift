import Testing
import Foundation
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

    @Test func typedQueriesParse() {
        #expect(MacDemoScreen.typedQueries(arguments: ["FastTab", "-FastTabDemoType", "lis, not,"], demoEnabled: true) == ["lis", "not"])
        #expect(MacDemoScreen.typedQueries(arguments: ["FastTab", "-FastTabDemoType", "lis"], demoEnabled: false).isEmpty)
        #expect(MacDemoScreen.typedQueries(arguments: ["FastTab", "-FastTabDemoType"], demoEnabled: true).isEmpty)
        #expect(MacDemoScreen.reader.settingsTab == nil)
    }

    @Test func jumpLogAppendsLines() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jumps-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: file) }
        MacDemoMode.logJump(browser: "Safari", url: "https://a.example", to: file)
        MacDemoMode.logJump(browser: "Google Chrome", url: "https://b.example", to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "Safari\thttps://a.example\nGoogle Chrome\thttps://b.example\n")
    }
}
