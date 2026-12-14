import Foundation
import IndieCommandBar

/// Order of agents inside one section.
enum AgentRanking {
    /// - Working / Parked: higher frecency (the user's own past switches, keyed by
    ///   agent id) first; ties, including every never-visited agent, keep the
    ///   status client's order.
    /// - Needs you: agents waiting on the user (`isWaitingOnYou`: a question or permission box,
    ///   answerable here or not) come first (they cannot go on without the user). Beyond that the client's order is
    ///   urgency, and a snapshot does not expose urgency levels, so ties cannot
    ///   be told apart from real differences: keep the client's order as is.
    /// - Ended / Sleeping: newest first as delivered; frecency would bury the most recent.
    static func ordered(
        _ agents: [AgentSnapshot],
        in section: AgentSection,
        frecency: [String: FrecencyEntry],
        now: Date
    ) -> [AgentSnapshot] {
        switch section {
        case .needsYou, .olderQuestions, .suggested:
            // The dashboard's order (`waitOrder`, its urgency then age); rows without one keep theirs, after.
            let ordered = agents.enumerated()
                .sorted { ($0.element.waitOrder ?? Int.max, $0.offset) < ($1.element.waitOrder ?? Int.max, $1.offset) }
                .map(\.element)
            return ordered.filter(\.isWaitingOnYou) + ordered.filter { !$0.isWaitingOnYou }
        case .ended, .sleeping:
            return agents
        case .working, .finished, .parked:
            return orderedByFrecency(agents, frecency: frecency, now: now)
        }
    }

    /// Higher frecency first; ties (including every never-visited agent) keep the given order.
    /// What Working/Parked already do, and what `AgentListGrouping` uses for siblings inside a
    /// chief's group and inside Unassigned — those aren't an `AgentSection`, so they don't go
    /// through the switch above.
    static func orderedByFrecency(_ agents: [AgentSnapshot], frecency: [String: FrecencyEntry], now: Date) -> [AgentSnapshot] {
        agents.enumerated()
            .map { (index: $0.offset, agent: $0.element, score: score(for: $0.element, frecency, now)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.agent)
    }

    private static func score(for agent: AgentSnapshot, _ frecency: [String: FrecencyEntry], _ now: Date) -> Double {
        frecency[agent.id].map { Frecency.score($0, now: now) } ?? 0
    }
}
