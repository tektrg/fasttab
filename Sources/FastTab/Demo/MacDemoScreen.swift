import Foundation

/// Which screen demo mode opens at launch, so a script can screenshot or record every Mac
/// screen without clicks. Demo mode only: without `-FastTabAppStoreDemo YES` / `FASTTAB_DEMO=1`
/// the argument is ignored.
///
///   `open dist/FastTab.app --args -FastTabAppStoreDemo YES -FastTabDemoScreen bookmarks`
///
/// Values: `commandbar`, `search`, `bookmarks`, `history`, `highlights`, `settings`.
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

    static let launchArgument = "-FastTabDemoScreen"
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

    /// The Settings pane this screen opens, nil for command-bar screens.
    var settingsTab: SettingsTab? {
        switch self {
        case .highlights: return .highlights
        case .settings: return .general
        case .commandbar, .search, .bookmarks, .history: return nil
        }
    }
}
