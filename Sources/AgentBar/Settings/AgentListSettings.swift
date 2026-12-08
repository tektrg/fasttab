import Foundation
import IndieCommandBar

/// The user's choices about what the list shows. Pure value: `load`/`save`
/// move it in and out of UserDefaults, `applying(to:)` narrows a snapshot's
/// agents. Anything stored that is not one of the offered choices falls back
/// to that setting's default.
struct AgentListSettings: Equatable, Sendable {
    static let endedWindowHoursChoices = [1, 6, 24, 72]
    static let maxEndedRowsChoices = [0, 4, 8, 16]
    static let maxVisibleRowsRange = 6...16
    /// Days a sleeping Claude Desktop session stays listed; 0 = only found by search. The largest
    /// choice is the dashboard's own window (`desktop_sessions.SLEEPING_WINDOW_DAYS`, 14).
    static let sleepingListDaysChoices = [0, 1, 2, 3, 5, 7, 14]
    static let sleepingSearchDaysChoices = [1, 2, 3, 5, 7, 14]

    static let endedWindowHoursKey = "listEndedWindowHours"
    static let maxEndedRowsKey = "listMaxEndedRows"
    static let showsNonClaudePanesKey = "listShowsNonClaudePanes"
    static let showsClaudeOutsideHerdrKey = "listShowsClaudeOutsideHerdr"
    static let showsAntigravityAgentsKey = "listShowsAntigravityAgents"
    static let maxVisibleRowsKey = "listMaxVisibleRows"
    static let sleepingListDaysKey = "listSleepingListDays"
    static let sleepingSearchDaysKey = "listSleepingSearchDays"

    /// Defaults are the previously hard-coded behaviour.
    static let standard = AgentListSettings(
        endedWindowHours: Int(EndedAgentMapper.endedWindowSeconds / 3_600),
        maxEndedRows: EndedAgentMapper.maxEndedCount,
        showsNonClaudePanes: true,
        showsClaudeOutsideHerdr: true,
        maxVisibleRows: AgentPanelMetrics.defaultMaxVisibleRows
    )

    var endedWindowHours: Int
    var maxEndedRows: Int
    /// Plain shells and other CLIs (OpenCode) whose status is a best guess (`AgentSnapshot.isBestGuessNonClaudePane`).
    /// Claude agents on another machine are not affected (no hook data, but Claude).
    var showsNonClaudePanes: Bool
    /// Status-only Claude sessions outside herdr (Claude Desktop, CLI in tmux): `AgentHost`.
    var showsClaudeOutsideHerdr: Bool
    /// Google Antigravity sessions (`AgentHost.antigravity`).
    var showsAntigravityAgents: Bool = true
    /// Rows shown before the list scrolls.
    var maxVisibleRows: Int
    /// Sleeping Claude Desktop sessions (`AgentSection.sleeping`) last active within this many days
    /// are listed; while searching, `sleepingSearchDays` (or this, if larger) applies instead.
    /// Defaults 3 / 7 days: PO call 2026-09-27.
    var sleepingListDays: Int = 3
    var sleepingSearchDays: Int = 7
    /// Where the panel sits. Agent Bar's own copy of the shared appearance choice (default bottom-right).
    var placement: CommandBarPlacement = .bottomRight
    /// True (default): the panel is only as tall as its rows, up to `maxVisibleRows`. False: always that tall.
    var fitsContent: Bool = true
    /// The panel's accent colour (shared appearance choice; `.system` = the Mac's accent, the old look).
    var accent: CommandBarAccent = .system

    /// Agent Bar's appearance keys. Rows-before-scrolling keeps its older key.
    static let appearanceKeys: CommandBarAppearanceKeys = {
        var keys = CommandBarAppearanceKeys(prefix: "AgentBar")
        keys.rowLimit = maxVisibleRowsKey
        return keys
    }()

    /// The shared appearance model's view of these settings (what the shared settings section edits).
    /// Agent Bar draws neither a background toggle nor Minimal rows yet, so those stay at their defaults.
    var appearance: CommandBarAppearanceSettings {
        get { CommandBarAppearanceSettings(rowLimit: maxVisibleRows, placement: placement, fitsContent: fitsContent, accent: accent) }
        set {
            maxVisibleRows = newValue.rowLimit
            placement = newValue.placement
            fitsContent = newValue.fitsContent
            accent = newValue.accent
        }
    }

    var endedWindowSeconds: TimeInterval { TimeInterval(endedWindowHours) * 3_600 }

    /// How recently a sleeping session must have been active to show.
    func sleepingWindowSeconds(isSearching: Bool) -> TimeInterval {
        TimeInterval(isSearching ? max(sleepingListDays, sleepingSearchDays) : sleepingListDays) * 86_400
    }

    static func load(from defaults: UserDefaults) -> AgentListSettings {
        let standard = Self.standard
        let appearance = CommandBarAppearanceSettings.load(
            from: defaults, keys: appearanceKeys, fallback: standard.appearance, rowLimitRange: maxVisibleRowsRange
        )
        return AgentListSettings(
            endedWindowHours: choice(defaults, endedWindowHoursKey, in: endedWindowHoursChoices, fallback: standard.endedWindowHours),
            maxEndedRows: choice(defaults, maxEndedRowsKey, in: maxEndedRowsChoices, fallback: standard.maxEndedRows),
            showsNonClaudePanes: defaults.object(forKey: showsNonClaudePanesKey) as? Bool ?? standard.showsNonClaudePanes,
            showsClaudeOutsideHerdr: defaults.object(forKey: showsClaudeOutsideHerdrKey) as? Bool ?? standard.showsClaudeOutsideHerdr,
            showsAntigravityAgents: defaults.object(forKey: showsAntigravityAgentsKey) as? Bool ?? standard.showsAntigravityAgents,
            maxVisibleRows: appearance.rowLimit,
            sleepingListDays: choice(defaults, sleepingListDaysKey, in: sleepingListDaysChoices, fallback: standard.sleepingListDays),
            sleepingSearchDays: choice(defaults, sleepingSearchDaysKey, in: sleepingSearchDaysChoices, fallback: standard.sleepingSearchDays),
            placement: appearance.placement,
            fitsContent: appearance.fitsContent,
            accent: appearance.accent
        )
    }

    func save(to defaults: UserDefaults) {
        defaults.set(endedWindowHours, forKey: Self.endedWindowHoursKey)
        defaults.set(maxEndedRows, forKey: Self.maxEndedRowsKey)
        defaults.set(showsNonClaudePanes, forKey: Self.showsNonClaudePanesKey)
        defaults.set(showsClaudeOutsideHerdr, forKey: Self.showsClaudeOutsideHerdrKey)
        defaults.set(showsAntigravityAgents, forKey: Self.showsAntigravityAgentsKey)
        defaults.set(maxVisibleRows, forKey: Self.maxVisibleRowsKey)
        defaults.set(sleepingListDays, forKey: Self.sleepingListDaysKey)
        defaults.set(sleepingSearchDays, forKey: Self.sleepingSearchDaysKey)
        defaults.set(placement.rawValue, forKey: Self.appearanceKeys.placement)
        defaults.set(fitsContent, forKey: Self.appearanceKeys.fitsContent)
        defaults.set(accent.rawValue, forKey: Self.appearanceKeys.accent)
    }

    /// The agents that pass these settings, order kept. Ended rows arrive newest
    /// first, so the cap keeps the newest. `isSearching` widens the sleeping-session window.
    func applying(to agents: [AgentSnapshot], isSearching: Bool = false) -> [AgentSnapshot] {
        var endedKept = 0
        let sleepingWindow = sleepingWindowSeconds(isSearching: isSearching)
        return agents.filter { agent in
            if !showsNonClaudePanes && agent.isBestGuessNonClaudePane { return false }
            if case .antigravity = agent.host {
                if !showsAntigravityAgents { return false }
            } else if !showsClaudeOutsideHerdr && !agent.host.isHerdr {
                return false
            }
            // A question is never aged out: an old one waits in Older questions (the dashboard's section).
            if agent.section.asksTheUser || agent.section == .parked { return true }
            if agent.section == .sleeping || agent.isSleepingSession { return sleepingWindow > 0 && (agent.secondsInStatus ?? .infinity) <= sleepingWindow }
            guard agent.section == .ended else { return true }
            guard (agent.secondsInStatus ?? 0) <= endedWindowSeconds, endedKept < maxEndedRows else { return false }
            endedKept += 1
            return true
        }
    }

    private static func choice(_ defaults: UserDefaults, _ key: String, in choices: [Int], fallback: Int) -> Int {
        guard let stored = defaults.object(forKey: key) as? Int, choices.contains(stored) else { return fallback }
        return stored
    }
}
