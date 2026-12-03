import Foundation
import IndieBrowserTabs

/// Row action "Move Tab to New Window" (⋯ menu of a live tab row). Mechanics live in IndieLibKit
/// (`BrowserTabDetacher`); this decides when the action shows and what the user is told.
enum FastTabMoveToNewWindow {
    /// The browser to move the tab in, or nil to hide the action: only live (not ghost) tabs of a
    /// supported browser (Safari, Chrome, Edge, Brave, Ardia; not Arc, Finder or unknown browsers).
    static func browser(for result: BrowserSearchResult) -> ScriptableBrowser? {
        guard result.type == .tab, !result.isGhost else { return nil }
        return BrowserTabDetachSpec.browser(appName: result.browserName)
    }

    /// Profile names to reopen in when the page has to reload (display name first, then folder).
    static func profiles(for result: BrowserSearchResult) -> [String] {
        [result.profileName, result.profileDirectory].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// nil = the tab moved: hide the bar so the new window is in view. Otherwise what to show.
    static func feedback(for outcome: BrowserTabDetacher.Outcome, browserName: String) -> FastTabRowFeedback? {
        switch outcome {
        case .movedByMenu, .reopened: return nil
        case .reopenedOldTabKept: return .toast("Opened in a new window; the old tab is still open")
        case .alreadyAlone: return .toast("This tab is already alone in its window")
        case .tabGone: return .error("That tab is no longer open")
        case .notRunning: return .error("\(browserName) isn't running")
        case .permissionDenied:
            return .error("Fast Tab can't control \(browserName). Allow it in System Settings › Privacy & Security › Automation")
        case .needsAccessibility:
            return .error("Moving this tab needs Accessibility access for Fast Tab (System Settings › Privacy & Security › Accessibility)")
        case .unsupported: return .error("\(browserName) can't move tabs to a new window")
        case .failed: return .error("Couldn't move the tab to a new window")
        }
    }
}
