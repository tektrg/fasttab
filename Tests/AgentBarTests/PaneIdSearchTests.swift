import Foundation
import Testing
@testable import AgentBar

/// Search by herdr pane id (`PaneIdSearch`), against the fixture the web app's matcher also runs
/// (`dashboard/ui/src/__tests__/agentmatch-paneid.test.ts`, which fails when its byte copy drifts).
struct PaneIdSearchTests {
    private struct Fixture: Decodable {
        struct Row: Decodable {
            let name: String
            let paneId: String?
            let tabId: String?
            let latestLine: String
        }
        struct Case: Decodable {
            let query: String
            let matches: [[String?]]
        }
        let rows: [Row]
        let cases: [Case]
    }

    private func load() throws -> Fixture {
        let url = try #require(Bundle.module.url(forResource: "pane-id-search", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    private func agent(_ row: Fixture.Row) -> AgentSnapshot {
        AgentSnapshot(
            id: row.name, label: row.name, projectName: nil, cwd: nil, paneId: row.paneId,
            section: .working, statusText: row.latestLine, secondsInStatus: 60,
            hasUnpushedCommits: false, unpushedText: nil, promptExcerpt: row.latestLine,
            canFocus: true, hasHookData: true, tabId: row.tabId, rowId: row.name
        )
    }

    /// The rows the list keeps, best first (relevance, then the given order: what `flatRows` does).
    private func found(_ agents: [AgentSnapshot], _ query: String) -> [AgentSnapshot] {
        let matching = AgentListBuilder.agents(agents, matching: query)
        let relevance = AgentListBuilder.relevance(of: matching, matching: query)
        return matching.enumerated()
            .sorted { l, r in
                let a = relevance[l.element.id] ?? 0, b = relevance[r.element.id] ?? 0
                return a != b ? a > b : l.offset < r.offset
            }
            .map(\.element)
    }

    @Test func sharedFixtureCases() throws {
        let fixture = try load()
        let agents = fixture.rows.map(agent)
        for testCase in fixture.cases {
            let got = found(agents, testCase.query).map { agent -> [String?] in
                let fit = PaneIdSearch.match(testCase.query, agent: agent).fit
                return [agent.label, fit.map { $0 == .exact ? "exact" : "partial" }]
            }
            #expect(got == testCase.matches, "query \(testCase.query)")
        }
    }

    @Test func matchedRowShowsItsPaneIdOnlyWhenTheIdMatched() throws {
        let agents = try load().rows.map(agent)
        let beta = try #require(agents.first { $0.label == "beta" })
        let zeta = try #require(agents.first { $0.label == "zeta" })
        #expect(PaneIdSearch.matchedIdLabel("p6", agent: beta) == "oracle:w4:p6")
        #expect(PaneIdSearch.matchedIdLabel("p6", agent: zeta) == nil)   // found by its text
        #expect(PaneIdSearch.matchedIdLabel("beta", agent: beta) == nil)
        #expect(PaneIdSearch.matchedIdLabel("", agent: beta) == nil)
    }

    @Test func wildcardAndRegexQueriesNeverReadIds() {
        let ids = PaneIdSearch.Ids(paneId: "w4:p6", tabId: "w4:t6")
        #expect(PaneIdSearch.match("*p6*", ids: ids).fit == nil)
        #expect(PaneIdSearch.match("/p6/", ids: ids).fit == nil)
        #expect(!PaneIdSearch.mayNameAnId("/p6/"))
    }

    @Test func remoteIdsSplitTheirMachine() {
        let ids = PaneIdSearch.Ids(paneId: "oracle:w4:p6", tabId: "w4:t6")
        #expect(ids.machine == "oracle")
        #expect(ids.pane == "w4:p6")
        #expect(ids.tab == "w4:t6")
        let local = PaneIdSearch.Ids(paneId: "w4:p6", tabId: nil)
        #expect(local.machine == nil)
        #expect(local.pane == "w4:p6")
    }

    @Test func dashboardTabIdReachesTheSnapshot() throws {
        let json = StatusFixtures.data("state-healthy") { root in
            var computed = root["computed"] as! [String: Any]
            computed["agents"] = (computed["agents"] as! [[String: Any]]).map { agent in
                guard agent["label"] as? String == "agent-four" else { return agent }
                return agent.merging(["paneId": "oracle:w4:p6", "tabId": "w4:t6"]) { _, new in new }
            }
            root["computed"] = computed
        }
        let snapshot = try StatusSnapshotBuilder.snapshot(fromJSON: json, fetchedAt: StatusFixtures.serverNow)
        let agent = try #require(snapshot.agent(labelled: "agent-four"))
        #expect(agent.tabId == "w4:t6")
        #expect(AgentListBuilder.agents(snapshot.agents, matching: "oracle t6").map(\.label) == ["agent-four"])
    }
}
