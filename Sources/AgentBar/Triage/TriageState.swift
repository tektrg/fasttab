import Foundation

/// The user's Park/Unpark presses the dashboard has not shown back yet.
///
/// The dashboard owns parking (`/api/parked`, shared with the web app, keyed by pinKey) and files
/// parked rows in the Parked section itself. This is only an overlay on top of that, keyed by
/// `AgentSnapshot.id`, so a press moves the row at once:
/// - a pending park moves a waiting or finished row to Parked until the dashboard says it is parked;
/// - a pending unpark moves a parked row back until the dashboard says it is not.
/// It also carries the pre-dashboard local park list (`TriageStore`, an older dashboard without
/// pinKeys) until that list is migrated. A row seen working or gone drops out of the overlay.
struct TriageState: Equatable, Sendable {
    private(set) var parkedIDs: Set<String>
    private(set) var unparkedIDs: Set<String>

    static let empty = TriageState(parkedIDs: [])

    init(parkedIDs: Set<String>, unparkedIDs: Set<String> = []) {
        self.parkedIDs = parkedIDs
        self.unparkedIDs = unparkedIDs
    }

    func isParked(_ id: String) -> Bool {
        parkedIDs.contains(id)
    }

    mutating func park(_ id: String) {
        parkedIDs.insert(id)
        unparkedIDs.remove(id)
    }

    mutating func unpark(_ id: String) {
        parkedIDs.remove(id)
        unparkedIDs.insert(id)
    }

    /// The dashboard refused a press: the row goes back to what the dashboard says.
    mutating func forget(_ id: String) {
        parkedIDs.remove(id)
        unparkedIDs.remove(id)
    }

    /// Reconciles with a fresh, healthy status snapshot (`agents` before `applying`): a press the
    /// dashboard now shows is done, a row seen working or no longer live is forgotten. Returns whether
    /// anything changed. Do not call with the agents of a `.down` snapshot: an unreachable dashboard
    /// would look like every agent vanishing.
    @discardableResult
    mutating func observe(_ agents: [AgentSnapshot]) -> Bool {
        let live = agents.filter(\.section.isLive)
        let liveIDs = Set(live.map(\.id))
        let workingIDs = Set(live.filter { $0.section == .working }.map(\.id))
        let serverParked = Set(live.filter { $0.section == .parked }.map(\.id))
        let parked = parkedIDs.filter { liveIDs.contains($0) && !workingIDs.contains($0) && !serverParked.contains($0) }
        let unparked = unparkedIDs.filter { serverParked.contains($0) }
        guard parked != parkedIDs || unparked != unparkedIDs else { return false }
        parkedIDs = parked
        unparkedIDs = unparked
        return true
    }

    /// The agents as the user sees them, order kept: pending parks (waiting or finished rows, never
    /// working ones) in Parked, pending unparks back where the dashboard files a row with or without
    /// a question.
    func applying(to agents: [AgentSnapshot]) -> [AgentSnapshot] {
        guard !parkedIDs.isEmpty || !unparkedIDs.isEmpty else { return agents }
        return agents.map { agent in
            let parkable = agent.section.asksTheUser || agent.section == .suggested || agent.section == .finished
            if parkable, parkedIDs.contains(agent.id) { return agent.placed(in: .parked) }
            if agent.section == .parked, unparkedIDs.contains(agent.id) {
                if agent.waitReason == ScreenDraft.suggestedReason { return agent.placed(in: .suggested) }
                return agent.placed(in: agent.waitReason != nil ? .needsYou : .finished)
            }
            return agent
        }
    }
}
