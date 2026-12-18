import Foundation
import IndieEdgeReveal

/// Which screen demo mode opens at launch, so a script can screenshot or record every Mac
/// screen without clicks. Demo mode only: without `-FastTabAppStoreDemo YES` / `FASTTAB_DEMO=1`
/// the argument is ignored.
///
///   `open dist/FastTab.app --args -FastTabAppStoreDemo YES -FastTabDemoScreen bookmarks`
///
/// Values: `commandbar`, `search`, `bookmarks`, `history`, `highlights`, `settings`, `reader`, `edge`, `actions`.
///
/// Screen recordings add `-FastTabDemoType "lis,not"` to `commandbar`: the bar types each query
/// one letter at a time, opens the top result, then reopens for the next one (`typedQueries`).
enum MacDemoScreen: String, CaseIterable, Equatable {
    /// The command bar, all tabs.
    case commandbar
    /// The command bar with a search typed (`searchQuery`).
    case search
    /// The command bar scoped to `@Bookmarks`.
    case bookmarks
    /// The command bar scoped to `@History`.
    case history
    /// Settings > Highlights.
    case highlights
    /// Settings > General.
    case settings
    /// The Mac reader window on a demo article (`MacDemoData.articles[0]`).
    case reader
    /// The bar opened from the top-right screen corner (edge/corner reveal).
    case edge
    /// The bar with the first row's swipe action (Copy Link) revealed.
    case actions

    static let launchArgument = "-FastTabDemoScreen"
    static let typeArgument = "-FastTabDemoType"
    /// Matches several demo articles and tabs.
    static let searchQuery = "read"

    /// Read once per process.
    static let atLaunch: MacDemoScreen? = parse(arguments: CommandLine.arguments, demoEnabled: MacDemoMode.isEnabled)

    /// Pure parser, for tests. Nil when demo mode is off, the argument is missing, or the value
    /// is unknown.
    static func parse(arguments: [String], demoEnabled: Bool) -> MacDemoScreen? {
        guard demoEnabled, let index = arguments.firstIndex(of: launchArgument) else { return nil }
        let next = arguments.index(after: index)
        guard next < arguments.endIndex else { return nil }
        return MacDemoScreen(rawValue: arguments[next].trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// Queries the bar types and opens, in order, for a screen recording. Read once per process.
    static let typedQueriesAtLaunch: [String] = typedQueries(arguments: CommandLine.arguments, demoEnabled: MacDemoMode.isEnabled)

    /// Pure parser, for tests: `-FastTabDemoType "lis, not"` → ["lis", "not"]. Empty when demo
    /// mode is off or the argument is missing.
    static func typedQueries(arguments: [String], demoEnabled: Bool) -> [String] {
        guard demoEnabled, let index = arguments.firstIndex(of: typeArgument) else { return [] }
        let next = arguments.index(after: index)
        guard next < arguments.endIndex else { return [] }
        return arguments[next].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Where the bar opens from: a screen corner for `edge`, else the usual centre.
    var revealStyle: EdgeRevealStyle? { self == .edge ? .topRightCorner : nil }

    /// The Settings pane this screen opens, nil for command-bar screens.
    var settingsTab: SettingsTab? {
        switch self {
        case .highlights: return .highlights
        case .settings: return .general
        case .commandbar, .search, .bookmarks, .history, .reader, .edge, .actions: return nil
        }
    }
}
