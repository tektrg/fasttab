import Foundation
import Testing
@testable import AgentBar

/// Suggested: Claude Code's after-turn suggested next message (dim placeholder in an idle pane's empty input box).
/// The payload is the dashboard's own (`Fixtures/needs-you-suggested.json`, a byte copy of
/// `dashboard/tests/fixtures/needs-you-suggested.json`), and so are the exact request bodies a Send suggestion /
/// Edit & send must send (`action`). An offer, never a question: not in Needs you, never "asks the user".
struct NeedsYouSuggestedTests {
    private static let suggestion = "run the test"

    private func fixture() throws -> [String: Any] {
        let url = try #require(Bundle.module.url(forResource: "needs-you-suggested", withExtension: "json", subdirectory: "Fixtures"))
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// The fixture's rows as a `/api/state` payload (`computed`), optionally without the needs-you entries.
    private func stateJSON(withEntries: Bool = true) throws -> Data {
        let root = try fixture()
        let agents = try #require(root["agents"])
        let entries = try #require(root["needsYou"])
        let computed: [String: Any] = ["agents": agents, "needsYou": withEntries ? entries : [Any]() as Any]
        return try JSONSerialization.data(withJSONObject: ["computed": computed])
    }

    private func payload(withEntries: Bool = true) throws -> DashboardPayload {
        try JSONDecoder().decode(DashboardPayload.self, from: stateJSON(withEntries: withEntries))
    }

    private func suggestedAgent(withEntries: Bool = true) throws -> AgentSnapshot {
        let payload = try payload(withEntries: withEntries)
        let agents = LiveAgentMapper.map(agents: payload.agents, needsYou: payload.needsYou, board: .empty)
        return try #require(agents.first)
    }

    /// A healthy `/api/state` (its feeds) whose only rows are the fixture's suggested row.
    private func snapshot() throws -> StatusSnapshot {
        let root = try fixture()
        let agents = try #require(root["agents"])
        let entries = try #require(root["needsYou"])
        let data = StatusFixtures.data("state-healthy") { object in
            var computed = object["computed"] as! [String: Any]
            computed["agents"] = agents
            computed["needsYou"] = entries
            object["computed"] = computed
        }
        return try StatusSnapshotBuilder.snapshot(fromJSON: data, fetchedAt: StatusFixtures.serverNow)
    }

    /// The fixture's `action.<mode>` body.
    private func expectedBody(_ mode: String) throws -> NSDictionary {
        let action = try #require(try fixture()["action"] as? [String: Any])
        return try #require(action[mode] as? NSDictionary)
    }

    private func body(_ request: DraftActionRequest) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? NSDictionary)
    }

    private func suggestionCard() throws -> DraftCard {
        let agent = try suggestedAgent()
        return DraftCard(agentID: agent.id, rowId: try #require(agent.rowId), draft: try #require(agent.screenDraft))
    }

    // MARK: - Decoding

    @Test func decodesTheSuggestedEntry() throws {
        let entry = try #require(try payload().needsYou.first)
        #expect(entry.kind == "suggested")
        #expect(entry.reason == "suggested")
        #expect(entry.answerMode == "draft")
        #expect(entry.section == "suggested")
        #expect(entry.draft?.text == Self.suggestion)
        #expect(entry.draft?.suggested == true)
        #expect(entry.lastMessage == "Created both files. Nothing was run.")
    }

    @Test func decodesTheSuggestedAgentRow() throws {
        let agent = try #require(try payload().agents.first)
        #expect(agent.section == "suggested")
        #expect(agent.reason == "suggested")
        #expect(agent.answerMode == "draft")
        #expect(agent.screenDraft == nil)
        #expect(agent.screenSuggestion?.text == Self.suggestion)
        #expect(agent.screenSuggestion?.turnRunning == false)
    }

    // MARK: - The row

    @Test func suggestedRowIsInSuggestedWithItsChipAndAPlainSuggestionButton() throws {
        let agent = try suggestedAgent()
        #expect(agent.section == .suggested)
        #expect(agent.waitReason == "suggested")
        #expect(agent.waitOrder == 0)
        #expect(agent.isSuggestion)
        #expect(!agent.isTypingDraft)
        #expect(agent.answersWithDraftCard)
        #expect(agent.screenDraft == ScreenDraft(text: Self.suggestion, suggested: true))
        #expect(agent.dashboardLastMessage == "Created both files. Nothing was run.")
        #expect(agent.statusText == "suggested: run the test")
        // An offer, not a question: nothing that keys on "asks the user" fires.
        #expect(agent.blocker == nil)
        #expect(!agent.awaitsPrompt)
        #expect(!agent.asksTheUser)
        #expect(!agent.isWaitingOnYou)
        #expect(!agent.section.asksTheUser)
        let lead = try #require(RowButtons.available(for: agent).first)
        #expect(lead.answersSuggestion)
        #expect(!lead.answersDraft)
        #expect(lead.label == "Suggestion")
        #expect(!lead.isBlockedAction)   // not red
        #expect(lead.isLeadAction)       // but always shown, like Draft
        #expect(RowButtons.unselectedStrip(RowButtons.available(for: agent)).map(\.button) == [.message])
        #expect(RowButtons.drawingOrder(RowButtons.available(for: agent)).last?.button == .message)
        #expect(RowButtons.usableButtons(for: agent).contains(.message))
        #expect(RowButtons.available(for: agent).contains { $0.button == .park })
    }

    /// The agent row alone (its `screenSuggestion`) is enough: the card still opens on the suggestion.
    @Test func agentRowAloneStillOffersTheSuggestion() throws {
        let agent = try suggestedAgent(withEntries: false)
        #expect(agent.section == .suggested)
        #expect(agent.screenDraft == ScreenDraft(text: Self.suggestion, suggested: true))
        #expect(agent.isSuggestion)
    }

    /// A suggestion the dashboard did not file under Suggested (e.g. parked: Parked wins) is not offered.
    @Test func aSuggestionOutsideSuggestedIsNotOffered() throws {
        let json = #"{"computed":{"agents":[{"paneId":"w1:p1","label":"a","rowId":"r","section":"working","answerMode":"draft","screenSuggestion":{"text":"hi"}}],"needsYou":[]}}"#
        let payload = try JSONDecoder().decode(DashboardPayload.self, from: Data(json.utf8))
        let agent = try #require(LiveAgentMapper.map(agents: payload.agents, needsYou: payload.needsYou, board: .empty).first)
        #expect(!agent.isSuggestion)
        #expect(!agent.answersWithDraftCard)
        let offers = RowButtons.available(for: agent).contains { $0.answersSuggestion }
        #expect(!offers)
    }

    // MARK: - The section

    @Test func suggestedSitsAfterTheQuestionsAndBeforeWorking() {
        #expect(Array(AgentSection.allCases.prefix(4)) == [.needsYou, .olderQuestions, .suggested, .working])
        #expect(AgentSection.olderQuestions < .suggested && AgentSection.suggested < .working)
        #expect(AgentSection.suggested.title == "Suggested")
        #expect(!AgentSection.suggested.startsCollapsed)
        #expect(!AgentSection.suggested.asksTheUser)
        #expect(AgentSection(serverSection: "suggested") == .suggested)
        #expect(AgentSection(storageKey: AgentSection.suggested.storageKey) == .suggested)
    }

    @Test func listShowsItUnderASuggestedHeaderNotInNeedsYou() throws {
        let snapshot = try snapshot()
        let presentation = AgentListBuilder.presentation(
            snapshot: snapshot, query: "", frecency: [:], now: StatusFixtures.serverNow)
        // The healthy fixture's other feeds add ended sessions; the only live row is the suggestion.
        #expect(presentation.agents.map(\.section).filter { $0 != .ended } == [.suggested])
        #expect(presentation.rows.contains { $0.id == AgentListRow.header(.suggested).id })
        #expect(presentation.hiddenCounts[.suggested] == nil)
        let needsYou = AgentListBuilder.needsYouAgents(snapshot: snapshot, settings: .standard, triage: .empty)
        #expect(needsYou?.isEmpty == true)
        #expect(CornerTabContent.summary(of: needsYou).count == 0)
    }

    /// A Suggested row is a done turn: the "agent done" cue, never the needs-answer one, never a corner card.
    @Test func arrivalIsADoneTurnNeverAQuestion() throws {
        let snapshot = try snapshot()
        let pool = try #require(AgentListBuilder.arrivalAgents(snapshot: snapshot, settings: .standard, triage: .empty))
        #expect(pool.map(\.section) == [.suggested])
        #expect(CornerTabContent.forArrivals(pool, among: pool)?.count == 0)
        #expect(CornerTabContent.forArrivals(pool, among: pool)?.soleCardableAgentID == nil)
        var planner = ArrivalSoundPlanner()
        let start = Date(timeIntervalSince1970: 1_000)
        let first = planner.observe(arrivals: pool, needsYou: pool, now: start)
        #expect(first == nil)
        let later = planner.observe(arrivals: [], needsYou: pool, now: start.addingTimeInterval(ArrivalSoundPlanner.holdSeconds))
        #expect(later == .agentDone)
    }

    @Test func parksAndUnparksBackToSuggested() throws {
        let agent = try suggestedAgent()
        let parked = TriageState(parkedIDs: [agent.id]).applying(to: [agent])
        #expect(parked.first?.section == .parked)
        let unparked = TriageState(parkedIDs: [], unparkedIDs: [agent.id]).applying(to: [agent.placed(in: .parked)])
        #expect(unparked.first?.section == .suggested)
    }

    // MARK: - Requests

    @Test func sendSuggestionSendsTheExactBody() throws {
        var card = try suggestionCard()
        let begun = card.begin(.submit)
        let request = try #require(begun)
        #expect(request.suggested == true)
        #expect(try body(request) == expectedBody("submit"))
        #expect(card.phase == .sending(.submit))
    }

    @Test func editAndSendSendsTheSuggestionAsReceivedAndTheEditedText() throws {
        var card = try suggestionCard()
        #expect(card.editedText == Self.suggestion)   // the box starts with the suggestion
        card.edit("run the test with -v")
        let begun = card.begin(.replace)
        let request = try #require(begun)
        #expect(try body(request) == expectedBody("replace"))
    }

    /// A typed draft's body is unchanged: no `suggested` key at all.
    @Test func typedDraftRequestHasNoSuggestedKey() throws {
        var card = DraftCard(agentID: "a", rowId: "r", draft: ScreenDraft(text: "x"))
        let begun = card.begin(.submit)
        let request = try #require(begun)
        let sent = try body(request)
        #expect(sent["suggested"] == nil)
        #expect(sent == ["rowId": "r", "actor": DashboardEndpoint.sessionActionActor, "mode": "submit", "draft": "x"] as NSDictionary)
    }

    @Test func endpointPostsTheSuggestionToTheDraftPath() throws {
        let endpoint = DashboardEndpoint(baseURL: URL(string: "http://127.0.0.1:9")!)
        let card = try suggestionCard()
        let request = endpoint.draftRequest(card.request(.submit))
        #expect(request.url?.path == "/api/session/draft")
        let httpBody = try #require(request.httpBody)
        let decoded = try JSONSerialization.jsonObject(with: httpBody) as? NSDictionary
        let sent = try #require(decoded)
        #expect(sent == (try expectedBody("submit")))
    }

    // MARK: - The card

    @Test func cardWordsFollowTheKind() throws {
        let suggestion = try suggestionCard()
        #expect(suggestion.isSuggestion)
        #expect(suggestion.chipText == "Suggested")
        #expect(suggestion.headerText == "Suggested by Claude")
        #expect(suggestion.submitTitle == "Send suggestion")
        #expect(suggestion.replaceTitle == "Edit & send")
        #expect(suggestion.sendingText == "Sending suggestion…")
        #expect(suggestion.sentText == "Suggestion sent")
        #expect(suggestion.notes.isEmpty)
        let typed = DraftCard(agentID: "a", rowId: "r", draft: ScreenDraft(text: "x"))
        #expect(typed.chipText == "Typing")
        #expect(typed.headerText == "Unsent draft in the terminal's input box")
        #expect(typed.submitTitle == "Submit draft")
        #expect(typed.replaceTitle == "Replace & send")
        #expect(typed.sendingText == "Sending draft…")
        #expect(typed.sentText == "Draft sent")
        #expect(SuggestedChipView.text == "Suggested")
        #expect(TypingChipView.text == "Typing")
    }

    @Test func refusalShowsOnTheCardAndNeverRetries() throws {
        var card = try suggestionCard()
        _ = card.begin(.submit)
        card.finish(.refused(error: "The suggestion changed. Nothing was sent.", code: "suggestion-changed"))
        #expect(card.phase == .failed("The suggestion changed. Nothing was sent."))
        #expect(card.errorText == "The suggestion changed. Nothing was sent.")
        #expect(card.canSubmit)   // a new press may go; nothing went on its own
    }

    @Test func refusalCodeComesThroughFromTheReply() {
        let reply = #"{"ok":false,"error":"The suggestion changed.","code":"suggestion-changed"}"#
        #expect(DashboardDraftResponse.outcome(body: Data(reply.utf8), statusCode: 409)
                == .refused(error: "The suggestion changed.", code: "suggestion-changed"))
    }

    // MARK: - The model

    @MainActor @Test func modelSendsOnePressAtATimeInTheSuggestionsWords() async throws {
        let agent = try suggestedAgent()
        let rowId = try #require(agent.rowId)
        let gate = DraftSendGate()
        let model = DraftCardModel()
        var sentAgents: [String] = []
        model.onSent = { sentAgents.append($0) }
        model.open(agent, send: { await gate.send($0) })
        #expect(model.card?.isSuggestion == true)
        model.pressSubmit()
        await waitUntil { gate.count == 1 }
        model.pressSubmit()
        model.pressReplace()
        await settleTasks()
        #expect(gate.count == 1)
        #expect(model.sendingText(rowId: rowId) == "Sending suggestion…")
        gate.reply(.sent(reason: "submitted"))
        await waitUntil { !sentAgents.isEmpty }
        #expect(sentAgents == [agent.id])
        #expect(model.lastSentText == "Suggestion sent")
        #expect(model.sendingText(rowId: rowId) == nil)
        #expect(try gate.requests.first.map { try body($0) } == expectedBody("submit"))
    }

    @MainActor @Test func modelOpensNothingForAPlainFinishedRow() throws {
        let agent = try suggestedAgent().placed(in: .finished)
        let model = DraftCardModel()
        model.open(agent, send: { _ in .sent(reason: nil) })
        #expect(model.card == nil)
    }
}
