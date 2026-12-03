import Foundation
import Testing
import IndieBrowserTabs
import IndieCommandBar
@testable import FastTab

/// ⋯ › Move Tab to New Window: when it shows, and what each outcome tells the user.
@MainActor
struct FastTabMoveToNewWindowTests {
    private func result(_ type: BrowserResultType = .tab, browser: String = "Google Chrome", ghost: Bool = false,
                        profile: String? = nil, folder: String? = nil) -> BrowserSearchResult {
        BrowserSearchResult(title: "A", url: "https://example.com/a", browserName: browser, type: type, timestamp: Date(),
                            windowIndex: 1, tabIndex: 2, profileName: profile, profileDirectory: folder, isGhost: ghost)
    }

    @Test func offeredOnlyForLiveTabsOfSupportedBrowsers() {
        for name in ["Safari", "Google Chrome", "Microsoft Edge", "Brave Browser", "Ardia"] {
            #expect(FastTabMoveToNewWindow.browser(for: result(browser: name)) != nil, "\(name)")
        }
        for name in ["Arc", "Finder", "Firefox", ""] {
            #expect(FastTabMoveToNewWindow.browser(for: result(browser: name)) == nil, "\(name)")
        }
        #expect(FastTabMoveToNewWindow.browser(for: result(ghost: true)) == nil)
        for type in [BrowserResultType.bookmark, .history, .sent, .fastTabList] {
            #expect(FastTabMoveToNewWindow.browser(for: result(type)) == nil)
        }
    }

    @Test func menuListsActionAfterOpenWhenOffered() {
        let titles = FastTabRowMenu.actions(for: result(), bridge: nil, offersPin: false, offersMoveToNewWindow: true).map(\.title)
        #expect(titles == ["Open in Google Chrome", "Move Tab to New Window", "Copy Link"])
        #expect(FastTabRowMenu.actions(for: result(), bridge: nil, offersPin: false).map(\.title) == ["Open in Google Chrome", "Copy Link"])
        #expect(!FastTabRowMenu.actions(for: result(browser: "Arc"), bridge: nil, offersPin: false, offersMoveToNewWindow: true)
            .contains { $0.id == FastTabRowMenu.moveToNewWindowID })
    }

    @Test func profilesPreferDisplayNameThenFolder() {
        #expect(FastTabMoveToNewWindow.profiles(for: result(profile: "Work", folder: "Profile 1")) == ["Work", "Profile 1"])
        #expect(FastTabMoveToNewWindow.profiles(for: result(profile: "", folder: nil)).isEmpty)
    }

    @Test func outcomesMapToFeedback() {
        func fb(_ o: BrowserTabDetacher.Outcome) -> FastTabRowFeedback? { FastTabMoveToNewWindow.feedback(for: o, browserName: "Safari") }
        #expect(fb(.movedByMenu) == nil)
        #expect(fb(.reopened) == nil)
        #expect(fb(.alreadyAlone) == .toast("This tab is already alone in its window"))
        #expect(fb(.reopenedOldTabKept) == .toast("Opened in a new window; the old tab is still open"))
        #expect(fb(.tabGone) == .error("That tab is no longer open"))
        #expect(fb(.notRunning) == .error("Safari isn't running"))
        if case .error(let m) = fb(.permissionDenied) { #expect(m.contains("Automation")) } else { Issue.record("denied") }
        if case .error(let m) = fb(.needsAccessibility) { #expect(m.contains("Accessibility")) } else { Issue.record("ax") }
        #expect(fb(.unsupported) == .error("Safari can't move tabs to a new window"))
        #expect(fb(.failed("x")) == .error("Couldn't move the tab to a new window"))
    }
}
