import Foundation
import IndieCommandBar
import IndieSearch

/// Turns the latest status snapshot into the list the panel shows: state
/// selection, parking (`TriageState`), the user's list settings, search
/// filtering, section grouping and ranking, and the Pinned section on top (`AgentPins`). Pure.
enum AgentListBuilder {
    static func presentation(
        snapshot rawSnapshot: StatusSnapshot?,
        query: String,
        frecency: [String: FrecencyEntry],
        now: Date,
        settings: AgentListSettings = .standard,
        triage: TriageState = .empty,
        view: AgentSavedView? = nil,
        expandedSections: Set<AgentSection> = [],
        pins: [AgentPin]? = nil
    ) -> AgentListPresentation {
        guard let received = rawSnapshot else { return .connecting }
        // Every row knows whether it is pinned (its ⋯ Pin / Unpin, its pin glyph); nil pins = no feature.
        let snapshot = pins == nil ? received : received.replacingAgents(AgentPins.marked(received.agents, pins: pins))

        if case .down(let reason) = snapshot.health {
            return AgentListPresentation(state: .feedDown(reason: reason), rows: [], showsBoardNote: false)
        }

        let note = !snapshot.boardIsCurrent
        if NewWorkerMode.isEntryCommand(query) {
            return AgentListPresentation(state: .newWorkerCommand, rows: [], showsBoardNote: note)
        }
        let isSearching = isSearchQuery(query)
        let shown = shownAgents(in: snapshot, settings: settings, triage: triage, isSearching: isSearching)
        guard !shown.isEmpty else {
            return AgentListPresentation(state: .noAgents, rows: [], showsBoardNote: note)
        }

        // A saved view (nil = the All page, today's list exactly): its own filter and grouping.
        if let view {
            let matching = agents(view.filter(shown), matching: query)
            guard !matching.isEmpty else {
                return AgentListPresentation(state: .noMatches, rows: [], showsBoardNote: note)
            }
            let rows = AgentViewGrouping.rows(
                for: matching, groupBy: view.groupBy, tree: snapshot.agentTree,
                isSearching: isSearching, frecency: frecency, now: now,
                relevance: relevance(of: matching, matching: query)
            )
            return collapsed(rows, isSearching: isSearching, expanded: expandedSections, note: note)
        }

        let matching = agents(shown, matching: query)
        guard !matching.isEmpty else {
            return AgentListPresentation(state: .noMatches, rows: [], showsBoardNote: note)
        }

        return collapsed(
            pinnedRows(pins: pins, in: snapshot, triage: triage, isSearching: isSearching)
                + rows(for: matching, tree: snapshot.agentTree, isSearching: isSearching, frecency: frecency, now: now,
                       relevance: relevance(of: matching, matching: query)),
            isSearching: isSearching, expanded: expandedSections, note: note
        )
    }

    /// The Pinned section, first on the All page (not while searching: the search finds the row in its own
    /// section). Matched against every agent, whatever the list settings hide: a pin always shows.
    static func pinnedRows(pins: [AgentPin]?, in snapshot: StatusSnapshot, triage: TriageState, isSearching: Bool) -> [AgentListRow] {
        guard let pins, !pins.isEmpty, !isSearching else { return [] }
        return AgentPins.rows(for: AgentPins.entries(pins: pins, agents: triage.applying(to: snapshot.agents)))
    }

    /// A collapsible section's header: its hidden count and which way a tap goes.
    static func headerTitle(_ section: AgentSection, hidden: Int?, expanded: Bool) -> String {
        guard section.startsCollapsed else { return section.title }
        if let hidden, hidden > 0 { return "\(section.title) (\(hidden)) ▸" }
        return expanded ? "\(section.title) ▾" : section.title
    }

    /// A collapsed section (`AgentSection.startsCollapsed`: Older questions) keeps only its header until the
    /// user opens it (`expanded`); a search shows everything. The hidden rows are still there to search.
    static func collapsed(
        _ rows: [AgentListRow], isSearching: Bool, expanded: Set<AgentSection>, note: Bool
    ) -> AgentListPresentation {
        var kept: [AgentListRow] = []
        var hidden: [AgentSection: Int] = [:]
        var hiding: AgentSection?
        for row in rows {
            if case .header(let section) = row {
                hiding = !isSearching && section.startsCollapsed && !expanded.contains(section) ? section : nil
                kept.append(row)
                continue
            }
            if let hiding {
                if case .agent = row { hidden[hiding, default: 0] += 1 }
                continue
            }
            kept.append(row)
        }
        var presentation = AgentListPresentation(state: .list, rows: kept, showsBoardNote: note)
        presentation.hiddenCounts = hidden
        return presentation
    }

    /// The agents the user can see: parking and list settings applied. Searching also brings in
    /// older sleeping sessions (`AgentListSettings.sleepingSearchDays`).
    static func shownAgents(
        in snapshot: StatusSnapshot, settings: AgentListSettings, triage: TriageState, isSearching: Bool = false
    ) -> [AgentSnapshot] {
        settings.applying(to: triage.applying(to: snapshot.agents), isSearching: isSearching)
    }

    /// What is in the Needs you section, whatever the search says. Nil without a
    /// trustworthy reading (no snapshot yet, or the feed is down).
    static func needsYouAgents(snapshot: StatusSnapshot?, settings: AgentListSettings, triage: TriageState) -> [AgentSnapshot]? {
        guard let snapshot, !snapshot.health.isDown else { return nil }
        return shownAgents(in: snapshot, settings: settings, triage: triage).filter { $0.section == .needsYou }
    }

    /// Needs you plus Finished and Suggested: the agents whose arrival is news (a question to answer, or a turn
    /// just done: the "agent done" sound — a Suggested row is a done turn that left an offer, never a question).
    /// Only Needs you is counted as waiting (`needsYouAgents`).
    static func arrivalAgents(snapshot: StatusSnapshot?, settings: AgentListSettings, triage: TriageState) -> [AgentSnapshot]? {
        guard let snapshot, !snapshot.health.isDown else { return nil }
        return shownAgents(in: snapshot, settings: settings, triage: triage)
            .filter { $0.section == .needsYou || $0.section == .finished || $0.section == .suggested }
    }

    /// A query that filters: any words, or a `*wildcard*` / `/regex/` (`TextPattern`).
    static func isSearchQuery(_ query: String) -> Bool {
        !SearchBoxQuery(query).isEverything
    }

    /// The shared search-box match (IndieSearch `SearchBoxQuery`, prepared once per query):
    /// a blank query matches all; a whole-query `*wildcard*` or `/regex/` must match the label,
    /// project, folder, prompt excerpt or status text; otherwise every query word must appear
    /// in one of them (accent- and case-insensitive).
    /// A sleeping row's status text is only its age ("Sleeping · 2d ago"), so just "Sleeping"
    /// is searched: otherwise "ag" (…agentbar) or "d" would match every sleeping session via "ago".
    /// A word naming the row's herdr pane or tab id ("w4:p6", "p6", "oracle:w4:p6") counts as found
    /// (`PaneIdSearch`); the other words still match the texts above.
    static func agents(_ agents: [AgentSnapshot], matching query: String) -> [AgentSnapshot] {
        let searchQuery = SearchBoxQuery(query)
        guard !searchQuery.isEverything else { return agents }
        guard PaneIdSearch.mayNameAnId(query) else { return agents.filter { searchQuery.matches(searchTexts(of: $0)) } }
        return agents.filter { agent in
            let paneMatch = PaneIdSearch.match(query, agent: agent)
            guard paneMatch.fit != nil else { return searchQuery.matches(searchTexts(of: agent)) }
            return SearchBoxQuery(paneMatch.rest).matches(searchTexts(of: agent))
        }
    }

    /// Per matching agent, how well it fits the typed words (IndieSearch `SearchRelevance`; the label
    /// is the "title"). Empty for blank, wildcard and regex queries: they keep the usual order.
    /// A row found by its pane id outranks every text match (`paneFitBonus`); an exact id ("w4:p6")
    /// outranks a partial one ("p6").
    static func relevance(of agents: [AgentSnapshot], matching query: String) -> [String: Int] {
        let searchQuery = SearchBoxQuery(query)
        guard case .words = searchQuery.kind else { return [:] }
        let readsIds = PaneIdSearch.mayNameAnId(query)
        return Dictionary(agents.map { agent in
            let keys = searchTexts(of: agent).compactMap { $0 }.map(foldForMatching)
            let paneMatch = readsIds ? PaneIdSearch.match(query, agent: agent) : nil
            guard let paneMatch, let fit = paneMatch.fit else { return (agent.id, searchQuery.relevance(foldedKeys: keys)) }
            return (agent.id, paneFitBonus * fit.rawValue + SearchBoxQuery(paneMatch.rest).relevance(foldedKeys: keys))
        }, uniquingKeysWith: max)
    }

    /// Above any text score (`SearchRelevance` gives at most ~125 per word).
    static let paneFitBonus = 10_000

    /// The texts a query word may match. A row on another machine adds that machine's name (the prefix of
    /// its pane id, e.g. "oracle"), so "oracle w4:p6" finds it.
    private static func searchTexts(of agent: AgentSnapshot) -> [String?] {
        let statusKey = agent.section == .sleeping ? SleepingSessionMapper.statusPrefix : agent.statusText
        let machine = PaneIdSearch.Ids(paneId: agent.paneId, tabId: nil).machine
        return [agent.label, agent.projectName, agent.cwd, agent.promptExcerpt, statusKey, machine]
    }

    /// While searching, or before a non-empty tree has loaded: the old flat status sections
    /// (Needs you/Working/Parked/Ended). Otherwise the PO's "Nest inside each section" grouping
    /// (`AgentListGrouping`) — same sections, same order, same ranking, with each section's workers
    /// nested under their chief's anchor row.
    static func rows(for agents: [AgentSnapshot], tree: AgentTree?, isSearching: Bool, frecency: [String: FrecencyEntry], now: Date, relevance: [String: Int] = [:]) -> [AgentListRow] {
        guard !isSearching, let tree, !tree.isEmpty else {
            return flatRows(for: agents, frecency: frecency, now: now, relevance: relevance)
        }
        return AgentListGrouping.rows(for: agents, tree: tree, frecency: frecency, now: now)
    }

    /// Sections in display order, empty ones skipped, each behind its header. What every section
    /// looked like before the hierarchy grouping existed, and what a search still shows.
    /// `relevance` (while searching): inside each section the best match goes first; the usual
    /// order (frecency, then the client's) breaks ties.
    static func flatRows(for agents: [AgentSnapshot], frecency: [String: FrecencyEntry], now: Date, relevance: [String: Int] = [:]) -> [AgentListRow] {
        AgentSection.allCases.flatMap { section -> [AgentListRow] in
            let inSection = agents.filter { $0.section == section }
            guard !inSection.isEmpty else { return [] }
            var ranked = AgentRanking.ordered(inSection, in: section, frecency: frecency, now: now)
            if !relevance.isEmpty {
                ranked = ranked.enumerated()
                    .sorted { l, r in
                        let a = relevance[l.element.id] ?? 0, b = relevance[r.element.id] ?? 0
                        return a != b ? a > b : l.offset < r.offset
                    }
                    .map(\.element)
            }
            return [.header(section)] + ranked.map { .agent($0, nesting: .flat) }
        }
    }
}
