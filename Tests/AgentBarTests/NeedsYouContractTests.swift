import Foundation
import Testing
@testable import AgentBar

/// The shared needs-you contract (`.claude/needs-you-contract.md`): the dashboard's payload for one
/// fixture state renders into exactly the expected sections here, in the web app
/// (`needs-you-contract.test.ts`) and in Python (`dashboard/tests/test_needs_you_sections.py`, which
/// also fails when this byte copy of `dashboard/tests/fixtures/needs-you-contract.json` drifts).
struct NeedsYouContractTests {
    private struct Fixture: Decodable {
        let now: Double
        let sections: [String: [String]]
        let pinned: [PinnedWant]
    }

    private struct PinnedWant: Decodable {
        let key: String
        let label: String?
        let notRunning: String?
    }

    private func load() throws -> (fixture: Fixture, snapshot: StatusSnapshot) {
        let url = try #require(Bundle.module.url(forResource: "needs-you-contract", withExtension: "json", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payload = try JSONSerialization.data(withJSONObject: try #require(root["statePayload"]))
        let snapshot = try StatusSnapshotBuilder.snapshot(fromJSON: payload, fetchedAt: Date(timeIntervalSince1970: fixture.now))
        return (fixture, snapshot)
    }

    /// The list as the panel shows it (collapsed sections opened), labels by section, in order.
    private func rendered(_ snapshot: StatusSnapshot, now: Double) -> [AgentSection: [String]] {
        let presentation = AgentListBuilder.presentation(
            snapshot: snapshot, query: "", frecency: [:], now: Date(timeIntervalSince1970: now),
            expandedSections: Set(AgentSection.allCases.filter(\.startsCollapsed))
        )
        return Dictionary(grouping: presentation.agents, by: \.section).mapValues { $0.map(\.label) }
    }

    @Test func everySectionMatchesTheDashboard() throws {
        let (fixture, snapshot) = try load()
        let got = rendered(snapshot, now: fixture.now)
        // Feed notices are not rows here: AgentBar shows a broken feed as its own state / stale mark.
        let feedNotices = Set(fixture.sections["needsYou", default: []].filter { $0.hasSuffix(" feed") })
        for (name, want) in fixture.sections {
            let section = try #require(AgentSection(serverSection: name), "unknown section \(name)")
            let rows = got[section, default: []]
            let expected = want.filter { !feedNotices.contains($0) }
            if section.asksTheUser {
                #expect(rows == expected, "section \(name), in the dashboard's order")
            } else {
                // Inside the other sections AgentBar ranks its own way (recent use); membership is the contract.
                #expect(rows.sorted() == expected.sorted(), "section \(name)")
            }
        }
    }

    @Test func olderQuestionsStartCollapsed() throws {
        let (fixture, snapshot) = try load()
        let presentation = AgentListBuilder.presentation(
            snapshot: snapshot, query: "", frecency: [:], now: Date(timeIntervalSince1970: fixture.now))
        #expect(!presentation.agents.contains { $0.section == .olderQuestions })
        #expect(presentation.hiddenCounts[.olderQuestions] == fixture.sections["olderQuestions"]?.count)
    }

    @Test func noRowIsListedTwice() throws {
        let (fixture, snapshot) = try load()
        let labels = rendered(snapshot, now: fixture.now).values.flatMap { $0 }
        #expect(Set(labels).count == labels.count)
    }

    /// Pins match rows by pinKey, newest first; a gone pin is Not running (same as the web's `pinnedEntries`).
    /// The Pinned section leads the list and each pinned row stays in its own section too.
    @Test func pinnedMatchesTheDashboardAndTheWeb() throws {
        let (fixture, snapshot) = try load()
        let pins = try #require(snapshot.pins)
        let entries = AgentPins.entries(pins: pins, agents: snapshot.agents)
        #expect(entries.map(\.pin.key) == fixture.pinned.map(\.key))
        #expect(entries.map { $0.agent?.label } == fixture.pinned.map(\.label))
        for (entry, want) in zip(entries, fixture.pinned) where want.label == nil {
            #expect(AgentPins.notRunningText(entry.pin) == want.notRunning)
        }
        let presentation = AgentListBuilder.presentation(
            snapshot: snapshot, query: "", frecency: [:], now: Date(timeIntervalSince1970: fixture.now), pins: pins)
        #expect(presentation.rows.first?.id == "group-\(AgentPins.headerKey)")
        #expect(presentation.rows.dropFirst().prefix(pins.count).map(\.id)
                == ["pinned-agent-s-perm", "pinned-oracle|demo|gone-agent", "pinned-agent-s-asleep", "pinned-agent-s-busy"])
        let shown = rendered(snapshot, now: fixture.now)
        for want in fixture.pinned {
            guard let label = want.label else { continue }
            #expect(shown.values.contains { $0.contains(label) }, "\(label) stays in its own section")
        }
    }
}
