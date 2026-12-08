import Foundation

/// AgentBar's own parked list from before the dashboard kept one (`/api/parked`), in its
/// UserDefaults domain. Read-only fallback: it still parks rows (an older dashboard without
/// pinKeys) until `AgentPanelModel` posts it to the dashboard once; then it is cleared and never
/// written again (the dashboard owns parking, presses in flight live only in memory).
struct TriageStore {
    static let defaultsKey = "parkedAgentIDs"
    static let migratedKey = "parkedAgentIDsMigrated"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The local list now lives on the dashboard.
    var isMigrated: Bool { defaults.bool(forKey: Self.migratedKey) }

    /// Unreadable data is treated as "nothing parked": an agent showing up in
    /// Needs you again is harmless, crashing on it is not.
    func load() -> TriageState {
        guard !isMigrated, let ids = defaults.stringArray(forKey: Self.defaultsKey) else { return .empty }
        return TriageState(parkedIDs: Set(ids))
    }

    /// Keeps the local list (pre-migration only: an older dashboard has no park store).
    func save(_ state: TriageState) {
        guard !isMigrated else { return }
        defaults.set(state.parkedIDs.sorted(), forKey: Self.defaultsKey)
    }

    func markMigrated() {
        defaults.set(true, forKey: Self.migratedKey)
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}
