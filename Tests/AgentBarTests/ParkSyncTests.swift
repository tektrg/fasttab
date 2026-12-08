import Foundation
import Testing
@testable import AgentBar

/// Park/Unpark go to the dashboard's shared park list (`/api/parked`), and the old local list is
/// posted there once. Against a fake source: nothing here touches a real dashboard.
@MainActor
struct ParkSyncTests {
    typealias F = AgentListFixtures

    final class ParkFakeSource: AgentStatusSource, @unchecked Sendable {
        struct Call: Equatable { let parked: Bool; let keys: [String] }
        let updates = AsyncStream<StatusSnapshot> { _ in }
        private let lock = NSLock()
        private var log: [Call] = []
        private var reply: AccountActionOutcome = .succeeded
        var calls: [Call] { lock.withLock { log } }
        var outcome: AccountActionOutcome {
            get { lock.withLock { reply } }
            set { lock.withLock { reply = newValue } }
        }

        func focus(paneId: String) async -> FocusResult { .success }
        func paneScreen(paneId: String) async -> PaneScreenResult { .failure("unused") }
        func perform(_ kind: SessionActionKind, rowId: String, confirmed: Bool) async -> SessionActionOutcome { .failed("unused") }
        func answer(paneId: String, choice: AnswerChoice, question: QuestionIdentity) async -> AnswerResult { .failed("unused") }
        func setParked(_ parked: Bool, pinKeys: [String]) async -> AccountActionOutcome {
            lock.withLock { log.append(Call(parked: parked, keys: pinKeys)) }
            return outcome
        }
    }

    private func row(_ id: String, section: AgentSection = .needsYou, pinKey: String? = nil) -> AgentSnapshot {
        var agent = F.agent(id, section: section)
        agent.pinKey = pinKey
        return agent
    }

    private func makeModel(_ defaults: UserDefaults, source: ParkFakeSource) -> AgentPanelModel {
        let model = AgentPanelModel(store: FrecencyStore(defaults: defaults), triageStore: TriageStore(defaults: defaults),
                                    now: { F.now })
        model.statusSource = source
        return model
    }

    @Test func parkPostsThePinKeyAndShowsParkedAtOnce() async {
        let source = ParkFakeSource()
        let model = makeModel(makeScratchDefaults("park-sync"), source: source)
        model.receive(F.snapshot([row("a", pinKey: "local|demo|a")]))
        model.press(.park, on: "a")
        #expect(model.presentation.agents.first?.section == .parked)
        await waitUntil { source.calls.contains(.init(parked: true, keys: ["local|demo|a"])) }
        #expect(source.calls.contains(.init(parked: true, keys: ["local|demo|a"])))
    }

    @Test func aRefusedParkPutsTheRowBack() async {
        let source = ParkFakeSource()
        source.outcome = .failed("nope")
        let model = makeModel(makeScratchDefaults("park-refused"), source: source)
        model.receive(F.snapshot([row("a", pinKey: "local|demo|a")]))
        model.press(.park, on: "a")
        await waitUntil { model.presentation.agents.first?.section == .needsYou }
        #expect(model.presentation.agents.first?.section == .needsYou)
    }

    @Test func unparkingARowParkedElsewherePostsUnpark() async {
        let source = ParkFakeSource()
        let model = makeModel(makeScratchDefaults("unpark-sync"), source: source)
        model.receive(F.snapshot([row("p", section: .parked, pinKey: "local|demo|p")]))
        model.press(.unpark, on: "p")
        #expect(model.presentation.agents.first?.section == .finished)
        await waitUntil { source.calls.contains(.init(parked: false, keys: ["local|demo|p"])) }
        #expect(source.calls.contains(.init(parked: false, keys: ["local|demo|p"])))
    }

    @Test func anOldDashboardWithoutPinKeysParksLocallyAndMigratesNothing() async {
        let source = ParkFakeSource()
        let defaults = makeScratchDefaults("park-old")
        let model = makeModel(defaults, source: source)
        model.receive(F.snapshot([row("a")]))
        model.press(.park, on: "a")
        await settleTasks()
        #expect(source.calls.isEmpty)
        #expect(model.presentation.agents.first?.section == .parked)
        #expect(TriageStore(defaults: defaults).load().parkedIDs == ["a"])
    }

    @Test func theLocalListIsPostedOnceThenCleared() async {
        let source = ParkFakeSource()
        let defaults = makeScratchDefaults("park-migrate")
        TriageStore(defaults: defaults).save(TriageState(parkedIDs: ["a", "b"]))
        let model = makeModel(defaults, source: source)
        let agents = [row("a", pinKey: "local|demo|a"), row("b", pinKey: "local|demo|b"), row("c", pinKey: "local|demo|c")]
        model.receive(F.snapshot(agents))
        #expect(model.presentation.agents.filter { $0.section == .parked }.map(\.id).sorted() == ["a", "b"])
        await waitUntil { TriageStore(defaults: defaults).isMigrated }
        #expect(source.calls == [.init(parked: true, keys: ["local|demo|a", "local|demo|b"])])
        #expect(TriageStore(defaults: defaults).load() == .empty)
        model.receive(F.snapshot(agents))
        await settleTasks()
        #expect(source.calls.count == 1)
    }

    @Test func aFailedMigrationKeepsTheLocalList() async {
        let source = ParkFakeSource()
        source.outcome = .failed("down")
        let defaults = makeScratchDefaults("park-migrate-fail")
        TriageStore(defaults: defaults).save(TriageState(parkedIDs: ["a"]))
        let model = makeModel(defaults, source: source)
        model.receive(F.snapshot([row("a", pinKey: "local|demo|a")]))
        await waitUntil { !source.calls.isEmpty }
        await settleTasks()
        #expect(!TriageStore(defaults: defaults).isMigrated)
        #expect(TriageStore(defaults: defaults).load().parkedIDs == ["a"])
        #expect(model.presentation.agents.first?.section == .parked)
    }

    @Test func nothingParkedLocallyMarksMigratedWithoutAPost() async {
        let source = ParkFakeSource()
        let defaults = makeScratchDefaults("park-migrate-empty")
        let model = makeModel(defaults, source: source)
        model.receive(F.snapshot([row("a", pinKey: "local|demo|a")]))
        await settleTasks()
        #expect(source.calls.isEmpty)
        #expect(TriageStore(defaults: defaults).isMigrated)
    }

    @Test func olderQuestionsStayCollapsedUntilOpened() {
        let source = ParkFakeSource()
        let model = makeModel(makeScratchDefaults("older-collapse"), source: source)
        model.receive(F.snapshot([row("now"), row("old", section: .olderQuestions)]))
        #expect(model.presentation.agents.map(\.id) == ["now"])
        #expect(model.presentation.hiddenCounts[.olderQuestions] == 1)
        #expect(model.presentation.rows.contains { if case .header(.olderQuestions) = $0 { true } else { false } })
        model.toggleSection(.olderQuestions)
        #expect(model.presentation.agents.map(\.id) == ["now", "old"])
        #expect(AgentListBuilder.headerTitle(.olderQuestions, hidden: 1, expanded: false) == "Older questions (1) ▸")
    }
}
