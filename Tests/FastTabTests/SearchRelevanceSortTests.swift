import Foundation
import Testing
import IndieSearch
@testable import FastTab

/// While searching, rows are ordered by how well they match inside each type tier; recency only breaks ties.
struct SearchRelevanceSortTests {
    private func row(_ title: String, _ type: BrowserResultType, age: TimeInterval, url: String = "https://example.com") -> BrowserSearchResult {
        BrowserSearchResult(title: title, url: url, browserName: "Chrome", type: type,
                            timestamp: Date(timeIntervalSince1970: 1_800_000_000 - age))
    }

    private func sorted(_ rows: [BrowserSearchResult], _ typed: String) -> [String] {
        sortBrowserSearchResults(rows, frecencyScore: nil, relevance: searchRelevance(for: SearchBoxQuery(typed))).map(\.title)
    }

    @Test func bestMatchBeatsNewerWeakMatchWithinATier() {
        let rows = [
            row("Github dashboard", .bookmark, age: 10),     // "hub" inside a word, newest
            row("The Hub dashboard", .bookmark, age: 100),   // word start
            row("Hub", .bookmark, age: 1000),                // exact, oldest
        ]
        #expect(sorted(rows, "hub") == ["Hub", "The Hub dashboard", "Github dashboard"])
    }

    @Test func recencyBreaksTiesBetweenEqualMatches() {
        let rows = [row("Hub old", .history, age: 500), row("Hub new", .history, age: 5)]
        #expect(sorted(rows, "hub") == ["Hub new", "Hub old"])
    }

    @Test func typeTiersStayInOrder() {
        let rows = [
            row("Hub", .history, age: 1),
            row("Github dashboard", .bookmark, age: 1),
            row("Hubble notes", .tab, age: 1),
        ]
        #expect(sorted(rows, "hub") == ["Hubble notes", "Github dashboard", "Hub"])
    }

    @Test func titleMatchBeatsUrlMatch() {
        let rows = [
            row("Dashboard", .bookmark, age: 1, url: "https://hub.example.com"),
            row("Hub dashboard", .bookmark, age: 100),
        ]
        #expect(sorted(rows, "hub") == ["Hub dashboard", "Dashboard"])
    }

    @Test func separatorlessQueryRanksJoinedTitleAboveSpanning() {
        let rows = [row("Ops Hub", .bookmark, age: 1), row("OpsHub", .bookmark, age: 100)]
        #expect(sorted(rows, "opshub") == ["OpsHub", "Ops Hub"])
    }

    @Test func blankAndPatternQueriesKeepRecencyOrder() {
        let rows = [row("Zeta", .bookmark, age: 100), row("Alpha", .bookmark, age: 1)]
        #expect(searchRelevance(for: SearchBoxQuery("")) == nil)
        #expect(searchRelevance(for: SearchBoxQuery("*alpha*")) == nil)
        #expect(sorted(rows, "") == ["Alpha", "Zeta"])
    }
}
