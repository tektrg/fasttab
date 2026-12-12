import Foundation
import Testing
@testable import AgentBar

/// Needs you › Typing: a Claude pane whose input box holds unsent text. The payload is the dashboard's own
/// (`Fixtures/needs-you-draft.json`, a byte copy of `dashboard/tests/fixtures/needs-you-draft.json`), and so are
/// the exact request bodies a Submit draft / Replace & send must send (`action`).
struct NeedsYouDraftTests {
    private static let draftText = "draft typed while working\nand a second line that is long enough to wrap around the terminal width because the owner keeps typing their thoughts here, more words\nthird"

    private func fixture() throws -> [String: Any] {
        let url = try #require(Bundle.module.url(forResource: "needs-you-draft", withExtension: "json", subdirectory: "Fixtures"))
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// The fixture's rows as a `/api/state` payload.
    private func payload() throws -> DashboardPayload {
        let root = try fixture()
        let state: [String: Any] = ["computed": ["agents": try #require(root["agents"]), "needsYou": try #require(root["needsYou"])]]
        return try JSONDecoder().decode(DashboardPayload.self, from: JSONSerialization.data(withJSONObject: state))
    }

    private func typingAgent() throws -> AgentSnapshot {
        let payload = try payload()
        let agents = LiveAgentMapper.map(agents: payload.agents, needsYou: payload.needsYou, board: .empty)
        return try #require(agents.first)
    }

    /// The fixture's `action.<mode>` body, as strings.
    private func expectedBody(_ mode: String) throws -> [String: String] {
        let action = try #require(try fixture()["action"] as? [String: Any])
        return try #require(action[mode] as? [String: String])
    }

    private func body(_ request: DraftActionRequest) throws -> [String: String] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: String])
    }

    // MARK: - Decoding

    @Test func decodesTheTypingEntry() throws {
        let entry = try #require(try payload().needsYou.first)
        #expect(entry.kind == "typing")
        #expect(entry.reason == "typing")
        #expect(entry.answerMode == "draft")
        #expect(entry.draft?.text == Self.draftText)
        #expect(entry.draft?.rows == 4)
        #expect(entry.draft?.collapsed == false)
        #expect(entry.draft?.truncated == false)
        #expect(entry.draft?.turnRunning == false)
        #expect(entry.lastMessage == "Done. What next?")
    }

    @Test func decodesTheTypingAgentRow() throws {
        let agent = try #require(try payload().agents.first)
        #expect(agent.reason == "typing")
        #expect(agent.answerMode == "draft")
        #expect(agent.section == "needsYou")
        #expect(agent.screenDraft?.text == Self.draftText)
        #expect(agent.screenDraft?.text?.contains("\n") == true)
    }

    /// Additive: an unknown reason or answer mode, or a draft of the wrong shape, costs only that value.
    @Test func unknownReasonAndOddDraftNeverFailTheRow() throws {
        let json = #"{"computed":{"agents":[{"paneId":"w1:p1","label":"a","reason":"brand-new-reason","answerMode":42,"screenDraft":"oops"}],"needsYou":[{"kind":"brand-new","paneId":"w1:p1","reason":"brand-new-reason","draft":[1]}]}}"#
        let payload = try JSONDecoder().decode(DashboardPayload.self, from: Data(json.utf8))
        #expect(payload.agents.first?.reason == "brand-new-reason")
        #expect(payload.agents.first?.answerMode == nil)
        #expect(payload.agents.first?.screenDraft == nil)
        #expect(payload.needsYou.first?.reason == "brand-new-reason")
        #expect(payload.needsYou.first?.draft == nil)
        let agents = LiveAgentMapper.map(agents: payload.agents, needsYou: payload.needsYou, board: .empty)
        #expect(agents.first?.screenDraft == nil)
        #expect(agents.first?.isTypingDraft == false)
    }

    // MARK: - The row

    @Test func typingRowIsInNeedsYouWithTheTypingChipAndDraftButton() throws {
        let agent = try typingAgent()
        #expect(agent.section == .needsYou)
        #expect(agent.waitReason == "typing")
        #expect(agent.isTypingDraft)
        #expect(agent.screenDraft == ScreenDraft(text: Self.draftText, rows: 4))
        #expect(agent.dashboardLastMessage == "Done. What next?")
        #expect(agent.blocker == nil)
        #expect(agent.statusText == "unsent draft: draft typed while working")
        let lead = try #require(RowButtons.available(for: agent).first)
        #expect(lead.answersDraft)
        #expect(lead.label == "Draft")
        #expect(lead.isBlockedAction)   // red, shown even when the row is not selected
        #expect(RowButtons.unselectedStrip(RowButtons.available(for: agent)).map(\.button) == [.message])
        #expect(RowButtons.usableButtons(for: agent).contains(.message))
    }

    @Test func aDraftOutsideAnswerModeDraftIsNotATypingRow() throws {
        let json = #"{"computed":{"agents":[{"paneId":"w1:p1","label":"a","rowId":"r","section":"working","screenDraft":{"text":"hi","rows":1}}],"needsYou":[]}}"#
        let payload = try JSONDecoder().decode(DashboardPayload.self, from: Data(json.utf8))
        let agent = try #require(LiveAgentMapper.map(agents: payload.agents, needsYou: payload.needsYou, board: .empty).first)
        #expect(agent.screenDraft == nil)
        let offersDraft = RowButtons.available(for: agent).contains { $0.answersDraft }
        #expect(!offersDraft)
    }

    // MARK: - Requests

    @Test func submitSendsTheExactBody() throws {
        let agent = try typingAgent()
        var card = DraftCard(agentID: agent.id, rowId: try #require(agent.rowId), draft: try #require(agent.screenDraft))
        let begun = card.begin(.submit)
        let request = try #require(begun)
        #expect(try body(request) == expectedBody("submit"))
        #expect(card.phase == .sending(.submit))
    }

    @Test func replaceSendsTheDraftAsReceivedAndTheEditedText() throws {
        let agent = try typingAgent()
        var card = DraftCard(agentID: agent.id, rowId: try #require(agent.rowId), draft: try #require(agent.screenDraft))
        #expect(card.editedText == Self.draftText)   // the box starts with the draft
        card.edit("edited text\nsecond line")
        let begun = card.begin(.replace)
        let request = try #require(begun)
        #expect(try body(request) == expectedBody("replace"))
    }

    @Test func endpointPostsToTheDraftPathAsAgentBar() throws {
        let endpoint = DashboardEndpoint(baseURL: URL(string: "http://127.0.0.1:9")!)
        let card = DraftCard(agentID: "a", rowId: "0f0e0d0c-draft-probe", draft: ScreenDraft(text: Self.draftText))
        let request = endpoint.draftRequest(card.request(.submit))
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/session/draft")
        #expect(request.value(forHTTPHeaderField: DashboardEndpoint.clientHeaderName) == DashboardEndpoint.clientHeaderValue)
        let httpBody = try #require(request.httpBody)
        let decoded = try JSONSerialization.jsonObject(with: httpBody) as? [String: String]
        let sent = try #require(decoded)
        #expect(sent == (try expectedBody("submit")))
    }

    @Test func replaceNeedsText() {
        var card = DraftCard(agentID: "a", rowId: "r", draft: ScreenDraft(text: "x"))
        card.edit("  \n ")
        #expect(!card.canReplace)
        let press1 = card.begin(.replace)
        #expect(press1 == nil)
        #expect(card.phase == .idle)
    }

    // MARK: - States

    @Test func secondPressWhileSendingIsIgnored() {
        var card = DraftCard(agentID: "a", rowId: "r", draft: ScreenDraft(text: "x"))
        let press2 = card.begin(.submit)
        #expect(press2 != nil)
        let press3 = card.begin(.submit)
        #expect(press3 == nil)
        let press4 = card.begin(.replace)
        #expect(press4 == nil)
        card.edit("changed")   // no edits while sending
        #expect(card.editedText == "x")
    }

    @Test func refusalShowsTheErrorAndNeverRetries() {
        var card = DraftCard(agentID: "a", rowId: "r", draft: ScreenDraft(text: "x"))
        _ = card.begin(.submit)
        card.finish(.refused(error: "the draft changed", code: "draft-changed"))
        #expect(card.phase == .failed("the draft changed"))
        #expect(card.errorText == "the draft changed")
        #expect(card.canSubmit)   // a new press may go; nothing went on its own
        card.edit("y")
        #expect(card.phase == .idle)
    }

    @Test func sentIsFinal() {
        var card = DraftCard(agentID: "a", rowId: "r", draft: ScreenDraft(text: "x"))
        _ = card.begin(.submit)
        card.finish(.sent(reason: "submitted"))
        #expect(card.phase == .sent)
        let press5 = card.begin(.submit)
        #expect(press5 == nil)
    }

    @Test func liveDraftIsFollowedOnlyWhileUntouched() {
        var card = DraftCard(agentID: "a", rowId: "r", draft: ScreenDraft(text: "x"))
        card.update(ScreenDraft(text: "xy"))
        #expect(card.draft.text == "xy")
        #expect(card.editedText == "xy")
        card.edit("mine")
        card.update(ScreenDraft(text: "xyz"))
        #expect(card.draft.text == "xy")   // what a press echoes is what the card showed
        #expect(card.editedText == "mine")
    }

    @Test func collapsedPasteSaysReplaceLeavesItOut() {
        let card = DraftCard(agentID: "a", rowId: "r", draft: ScreenDraft(text: "x", collapsed: true))
        #expect(card.notes == [DraftCard.collapsedNote])
        #expect(DraftCard.collapsedNote == "Part of this draft is a collapsed paste in the terminal — Replace & send will not include it.")
    }

    // MARK: - Replies

    @Test func repliesMapToOutcomes() {
        #expect(DashboardDraftResponse.outcome(body: Data(#"{"ok":true,"state":"sent","reason":"submitted"}"#.utf8), statusCode: 200)
                == .sent(reason: "submitted"))
        #expect(DashboardDraftResponse.outcome(body: Data(#"{"ok":false,"error":"agent is working","code":"working"}"#.utf8), statusCode: 409)
                == .refused(error: "agent is working", code: "working"))
        #expect(DashboardDraftResponse.outcome(body: Data(#"{"error":"not found"}"#.utf8), statusCode: 404)
                == .refused(error: DashboardDraftResponse.endpointMissingMessage, code: nil))
        #expect(DashboardDraftResponse.outcome(body: Data("<html>".utf8), statusCode: 500)
                == .uncertain(DashboardDraftResponse.unreadableMessage))
    }

    // MARK: - The model

    @MainActor @Test func modelSendsOnePressAtATimeAndShowsTheFailure() async throws {
        let agent = try typingAgent()
        let gate = DraftSendGate()
        let model = DraftCardModel()
        var sentAgents: [String] = []
        model.onSent = { sentAgents.append($0) }
        model.open(agent, send: { await gate.send($0) })
        model.pressSubmit()
        await waitUntil { gate.count == 1 }
        model.pressSubmit()
        model.pressReplace()
        await settleTasks()
        #expect(gate.count == 1)
        #expect(!model.canSubmit && !model.canReplace)
        #expect(model.isSending(rowId: try #require(agent.rowId)))
        gate.reply(.refused(error: "the draft changed", code: "draft-changed"))
        await waitUntil { model.card?.errorText != nil }
        #expect(model.card?.errorText == "the draft changed")
        #expect(model.canSubmit)
        await settleTasks()
        #expect(gate.count == 1)   // never retried on its own
        #expect(sentAgents.isEmpty)
        #expect(try gate.requests.first.map { try body($0) } == expectedBody("submit"))
    }

    @MainActor @Test func modelReportsSent() async throws {
        let agent = try typingAgent()
        let gate = DraftSendGate()
        let model = DraftCardModel()
        var sentAgents: [String] = []
        model.onSent = { sentAgents.append($0) }
        model.open(agent, send: { await gate.send($0) })
        model.edit("edited text\nsecond line")
        model.pressReplace()
        await waitUntil { gate.count == 1 }
        gate.reply(.sent(reason: "replaced"))
        await waitUntil { !sentAgents.isEmpty }
        #expect(sentAgents == [agent.id])
        #expect(model.card?.phase == .sent)
        #expect(try gate.requests.first.map { try body($0) } == expectedBody("replace"))
    }
}

/// Holds each draft send until the test replies, and records it.
final class DraftSendGate: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [DraftActionRequest] = []
    private var pending: [CheckedContinuation<DraftActionOutcome, Never>] = []

    var count: Int { lock.withLock { sent.count } }
    var requests: [DraftActionRequest] { lock.withLock { sent } }

    func send(_ request: DraftActionRequest) async -> DraftActionOutcome {
        await withCheckedContinuation { continuation in
            lock.withLock {
                sent.append(request)
                pending.append(continuation)
            }
        }
    }

    func reply(_ outcome: DraftActionOutcome) {
        let continuation = lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }
        continuation?.resume(returning: outcome)
    }
}
