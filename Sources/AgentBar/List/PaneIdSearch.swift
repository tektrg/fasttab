import Foundation
import IndieSearch

/// Finding an agent by its herdr pane id in the search box (owner ask 2026-12-17): "w4:p6", "p6",
/// "oracle:w4:p6" or "oracle w4:p6" find the agent in pane w4:p6 (on Oracle). Pure; the web app's
/// twin is `dashboard/ui/src/agentMatch.ts` (`paneIdFit`), both checked against the shared fixture
/// `Tests/AgentBarTests/Fixtures/pane-id-search.json`.
///
/// One typed word (split on whitespace only, so "w4:p6" stays whole) fits a row's ids:
/// - **exact**: the whole pane id ("w4:p6", or "oracle:w4:p6" with its machine) or tab id ("w4:t6");
/// - **partial**: just the pane ("p6") or tab ("t6") part. "p6" never matches "p61".
///
/// Case-insensitive. A word that fits is taken out of the query; the rest still has to match the
/// row's texts as usual (`AgentListBuilder.agents(_:matching:)`), so "oracle w4:p6" needs the
/// machine name too. A `*wildcard*` / `/regex/` query never reads ids.
enum PaneIdSearch {
    enum Fit: Int, Comparable, Sendable {
        case partial = 1
        case exact = 2

        static func < (lhs: Fit, rhs: Fit) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// A row's ids, lowercased: `machine` nil for this Mac.
    struct Ids: Equatable, Sendable {
        let machine: String?
        let pane: String?
        let tab: String?

        init(paneId: String?, tabId: String?) {
            let paneKey = paneId?.lowercased()
            var machine: String?
            if let paneKey, LatestMessageSource.isRemotePane(paneKey), let colon = paneKey.firstIndex(of: ":") {
                machine = String(paneKey[..<colon])
                pane = String(paneKey[paneKey.index(after: colon)...])
            } else if let paneKey, paneKey.hasPrefix("local:") {
                pane = String(paneKey.dropFirst("local:".count))
            } else {
                pane = paneKey.flatMap { $0.isEmpty ? nil : $0 }
            }
            self.machine = machine
            // The dashboard sends a remote row's tab id without its machine ("w4:t6").
            if let tabId, !tabId.isEmpty {
                tab = Self.stripMachine(tabId.lowercased(), machine)
            } else {
                tab = nil
            }
        }

        private static func stripMachine(_ id: String, _ machine: String?) -> String {
            guard let machine, id.hasPrefix(machine + ":") else { return id }
            return String(id.dropFirst(machine.count + 1))
        }

        var isEmpty: Bool { pane == nil && tab == nil }
    }

    /// How a match came out: the best fit (nil = no word named an id) and the query left over for the
    /// usual text match.
    struct Match: Equatable, Sendable {
        let fit: Fit?
        let rest: String
    }

    /// One whitespace-separated word against a row's ids.
    static func fit(of word: String, ids: Ids) -> Fit? {
        let word = word.lowercased()
        guard !word.isEmpty else { return nil }
        for id in [ids.pane, ids.tab].compactMap({ $0 }) {
            if word == id { return .exact }
            if let machine = ids.machine, word == "\(machine):\(id)" { return .exact }
        }
        for id in [ids.pane, ids.tab].compactMap({ $0 }) {
            if let last = id.split(separator: ":").last, word == last, id.contains(":") { return .partial }
        }
        return nil
    }

    /// The query against one row: words that fit its ids are taken out.
    static func match(_ query: String, ids: Ids) -> Match {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ids.isEmpty, !TextPattern.isPattern(trimmed) else { return Match(fit: nil, rest: query) }
        var best: Fit?
        var rest: [Substring] = []
        for word in trimmed.split(whereSeparator: \.isWhitespace) {
            if let fit = fit(of: String(word), ids: ids) {
                best = max(best ?? fit, fit)
            } else {
                rest.append(word)
            }
        }
        guard best != nil else { return Match(fit: nil, rest: query) }
        return Match(fit: best, rest: rest.joined(separator: " "))
    }

    static func match(_ query: String, agent: AgentSnapshot) -> Match {
        match(query, ids: Ids(paneId: agent.paneId, tabId: agent.tabId))
    }

    /// The id to show on a row found by its pane id ("oracle:w4:p6"), so the user sees why it matched;
    /// nil when the match did not come from an id.
    static func matchedIdLabel(_ query: String, agent: AgentSnapshot) -> String? {
        guard mayNameAnId(query), match(query, agent: agent).fit != nil else { return nil }
        return agent.paneId
    }

    /// Cheap pre-check: could any word name an id at all (herdr's shape `w…`/`p…`/`t…`, optionally
    /// machine-prefixed)? Lets a plain text query keep its one shared `SearchBoxQuery`.
    static func mayNameAnId(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !TextPattern.isPattern(trimmed) else { return false }
        return trimmed.split(whereSeparator: \.isWhitespace).contains { word in
            guard let last = word.split(separator: ":").last?.lowercased(), let first = last.first else { return false }
            return (first == "p" || first == "t") && last.count >= 2
        }
    }
}
