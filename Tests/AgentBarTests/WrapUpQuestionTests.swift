import Foundation
import Testing
@testable import AgentBar

/// Claude Desktop's end-of-turn question (wrap_up box), detected by the dashboard
/// (`transcript_wrap_up.py`) and sent as `wrapUpQuestion` on an idle row + its "blocked" needsYou entry:
/// the row waits on the user, stays messageable, and the message card's action buttons send the message.
struct WrapUpQuestionMapperTests {
    typealias S = StatusOnlyFixtures
    typealias I = InboxFixtures

    static let question = """
    {"ask": "Start building DATA-314 with slice 1?", "recap": "Plan ready.",
     "actions": [{"label": "Start slice 1", "message": "Start DATA-314 slice 1 now."}, {"label": "Adjust plan first"}]}
    """

    static func needsYou(question: String?) -> String {
        """
        {"kind": "blocked", "paneId": null, "detail": "Start building DATA-314 with slice 1?",
         "agentSession": "\(S.desktopSession)", "source": "claude-desktop", "sinceSec": 3,
         "hookRequest": null, "wrapUpQuestion": \(question ?? "null")}
        """
    }

    static func mapped(question: String?, withEntry: Bool = true) throws -> AgentSnapshot? {
        try S.snapshot(
            agents: [I.desktopRow(messageVia: "inbox")],
            needsYou: withEntry ? [needsYou(question: question)] : []
        ).agents.first
    }

    @Test func askPresentTheRowWaitsOnYouWithTheQuestion() throws {
        let row = try #require(try Self.mapped(question: Self.question))
        #expect(row.section == .needsYou)
        #expect(row.isWaitingOnYou)
        #expect(row.statusText == "Start building DATA-314 with slice 1?")
        #expect(row.wrapUpQuestion?.actions.map(\.label) == ["Start slice 1", "Adjust plan first"])
    }

    @Test func anActionWithoutAMessageSendsItsLabel() throws {
        let row = try #require(try Self.mapped(question: Self.question))
        #expect(row.wrapUpQuestion?.actions.map(\.message) == ["Start DATA-314 slice 1 now.", "Adjust plan first"])
    }

    @Test func theRowStillTakesAnInboxMessage() throws {
        let row = try #require(try Self.mapped(question: Self.question))
        #expect(row.blocker == nil)
        #expect(row.messagesViaInbox)
        #expect(RowButtons.usableButtons(for: row).contains(.message))
    }

    @Test func noQuestionOrNoEntryMeansNoCard() throws {
        // Ask absent / user replied: the dashboard sends no question and no needsYou entry.
        let plain = try #require(try Self.mapped(question: nil, withEntry: false))
        #expect(plain.wrapUpQuestion == nil)
        #expect(!plain.isWaitingOnYou)
        #expect(plain.messagesViaInbox)
    }

    /// Desktop's `blocked: true` wrap_up leaves the session `waiting`: still the question, still messageable.
    @Test func aWaitingSessionWithAWrapUpIsShownAndMessageable() throws {
        let row = try #require(try S.snapshot(
            agents: [I.desktopRow(messageVia: "inbox", status: "waiting", hookState: "blocked")],
            needsYou: [Self.needsYou(question: Self.question)]
        ).agents.first)
        #expect(row.isWaitingOnYou)
        #expect(row.statusText == "Start building DATA-314 with slice 1?")
        #expect(row.wrapUpQuestion != nil)
        #expect(row.messagesViaInbox)
        #expect(RowButtons.usableButtons(for: row).contains(.message))
    }

    @Test func aQuestionWithoutAskOrActionsIsIgnored() throws {
        let noAsk = try #require(try Self.mapped(question: #"{"ask": "  ", "actions": [{"label": "a"}]}"#))
        #expect(noAsk.wrapUpQuestion == nil)
        let noActions = try #require(try Self.mapped(question: #"{"ask": "Go?", "actions": []}"#))
        #expect(noActions.wrapUpQuestion == nil)
    }
}

@MainActor
struct WrapUpQuestionCardTests {
    typealias I = InboxFixtures

    static func agent() throws -> AgentSnapshot {
        try #require(try WrapUpQuestionMapperTests.mapped(question: WrapUpQuestionMapperTests.question))
    }

    @Test func aButtonSendsThatActionsMessageThroughTheInbox() async throws {
        let model = MessageCardModel(sentLabelSeconds: 6, loadSessionContext: { _ in .empty })
        let source = MessageFakeSource()
        model.statusSource = source
        let agent = try Self.agent()
        #expect(model.open(agent))
        let action = try #require(model.card?.wrapUpQuestion?.actions.first)
        model.pressWrapUpAction(action)
        await source.waitForRequests(1)
        #expect(source.screenReads == 0)
        #expect(source.sent == [.init(rowId: StatusOnlyFixtures.desktopSession, text: "Start DATA-314 slice 1 now.", confirmed: false)])
        model.pressWrapUpAction(action)   // a second press while sending is ignored
        #expect(source.sent.count == 1)
        source.reply(.sent(queued: false))
        await waitUntil { !model.isOpen }
    }

    @Test func anActionNotOnTheCardIsIgnored() throws {
        let model = MessageCardModel(sentLabelSeconds: 6, loadSessionContext: { _ in .empty })
        let source = MessageFakeSource()
        model.statusSource = source
        #expect(model.open(try Self.agent()))
        model.pressWrapUpAction(.init(label: "x", message: "rm"))
        #expect(model.card?.phase == .editing)
        #expect(source.sent.isEmpty)
    }
}

/// The real `/api/state` captured while a Claude Desktop wrap_up question was pending
/// (`Fixtures/wrap-up-pending-state.json`, trimmed to that session). Live test 2026-10-15: the data reached
/// the app intact and the row sat in Needs you, but with no blocker it drew no button until selected — it
/// looked like any idle row. The row now carries a red Answer that is visible unselected.
struct WrapUpLivePayloadTests {
    static func row() throws -> AgentSnapshot {
        let snapshot = try HookBridgeLivePayloadTests.snapshot("wrap-up-pending-state")
        let rows = AgentListBuilder.presentation(snapshot: snapshot, query: "", frecency: [:], now: Date()).rows
        #expect(rows.first == .header(.needsYou))
        return try #require(snapshot.agents.first { $0.wrapUpQuestion != nil })
    }

    @Test func theCapturedQuestionIsWaitingOnYouWithAVisibleRedAnswer() throws {
        let row = try Self.row()
        #expect(row.section == .needsYou)
        #expect(row.isWaitingOnYou)
        #expect(row.statusText == "Probe 2: please don't answer for ~60 seconds.")
        let first = try #require(RowButtons.available(for: row).first)
        #expect(first.button == .message && first.answersWrapUp && first.isBlockedAction && first.label == "Answer")
        #expect(row.wrapUpQuestion?.actions.map(\.message) == ["Waited 60s; read probe 2."])
    }
}

/// A new wrap_up question pops the corner tab (and plays the answer sound) the way a blocker does — once
/// per question, through the same `BlockedEpisodeTracker` / `ArrivalSoundPlanner` path.
struct WrapUpQuestionAnnounceTests {
    static func pops(_ tracker: inout BlockedEpisodeTracker, _ needsYou: [AgentSnapshot]) -> Bool {
        tracker.observe(needsYou)
    }

    static func agent(ask: String?) throws -> AgentSnapshot {
        var agent = StatusOnlyFixtures.desktopAgent()
        if let ask {
            let json = #"{"ask": "\#(ask)", "actions": [{"label": "Yes"}]}"#
            agent.wrapUpQuestion = WrapUpQuestion(try JSONDecoder().decode(DashboardWrapUpQuestion.self, from: Data(json.utf8)))
        }
        return agent
    }

    @Test func aNewQuestionPopsOnceAndNotOnRePoll() throws {
        var tracker = BlockedEpisodeTracker()
        #expect(!Self.pops(&tracker, [try Self.agent(ask: nil)]))           // baseline
        #expect(Self.pops(&tracker, [try Self.agent(ask: "Ship it?")]))      // new question
        #expect(!Self.pops(&tracker, [try Self.agent(ask: "Ship it?")]))     // re-poll
    }

    @Test func answeredThenANewQuestionPopsAgain() throws {
        var tracker = BlockedEpisodeTracker()
        _ = tracker.observe([])
        #expect(Self.pops(&tracker, [try Self.agent(ask: "Ship it?")]))
        #expect(!Self.pops(&tracker, []))                                    // answered: the agent works, leaves Needs you
        #expect(Self.pops(&tracker, [try Self.agent(ask: "Ship it?")]))      // asked again later
        #expect(Self.pops(&tracker, [try Self.agent(ask: "And slice 2?")]))  // a different question while still there
    }

    @Test func aWrapUpWithoutAskNeverPops() throws {
        var tracker = BlockedEpisodeTracker()
        _ = tracker.observe([])
        #expect(!Self.pops(&tracker, [try Self.agent(ask: nil)]))
        #expect(CornerTabContent.summary(of: [try Self.agent(ask: nil)]).blockedCount == 0)
    }

    @Test func theCornerTabStaysAndTheAnswerSoundPlays() throws {
        let asking = try Self.agent(ask: "Ship it?")
        #expect(CornerTabContent.summary(of: [asking]).blockedCount == 1)
        var planner = ArrivalSoundPlanner()
        let cue = planner.observe(arrivals: [asking], needsYou: [asking], now: Date())
        #expect(cue == .needsAnswer)
    }
}

/// A wrap_up button answer is flagged so the dashboard tags it as the user's (`wrapUpAnswer: true`); a typed
/// message is not. Consent-like actions carry the "May need confirming in Desktop" note.
struct WrapUpAnswerTagTests {
    static func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func aWrapUpAnswerIsFlaggedAndAPlainMessageIsNot() throws {
        let endpoint = DashboardEndpoint(baseURL: URL(string: "http://127.0.0.1:4711")!)
        let tagged = try Self.body(endpoint.messageRequest(rowId: "s", text: "Go", confirmed: false, isWrapUpAnswer: true))
        #expect(tagged["wrapUpAnswer"] as? Bool == true)
        #expect(tagged["text"] as? String == "Go")
        let plain = try Self.body(endpoint.messageRequest(rowId: "s", text: "Go", confirmed: false))
        #expect(plain["wrapUpAnswer"] == nil)
    }

    @Test func consentKeywordsAreWholeWords() {
        typealias A = WrapUpQuestion.Action
        #expect(A(label: "Start the probe session", message: "x").mayNeedConfirming)
        #expect(A(label: "Ship", message: "Merge the PR.").mayNeedConfirming)
        #expect(!A(label: "Start slice 1", message: "Start slice 1 now.").mayNeedConfirming)
        #expect(!A(label: "Pushover", message: "x").mayNeedConfirming)
    }
}

/// A sleeping Claude Desktop session whose transcript ended on a pending `wrap_up` question is promoted to
/// Needs you with a `.wake` message route, still bounded by the sleeping window, and wakes on confirm.
@MainActor
struct SleepingWrapUpQuestionTests {
    static let now: TimeInterval = 1_795_664_400

    static func decodeSleeping(_ json: String) throws -> [AgentSnapshot] {
        let sessions = try JSONDecoder().decode([DashboardSleepingSession].self, from: Data(json.utf8))
        return SleepingSessionMapper.map(sessions, serverNow: now)
    }

    static func sleepingRow(ageSeconds: TimeInterval = 3_600, withQuestion: Bool = true) throws -> AgentSnapshot {
        let question = withQuestion ? WrapUpQuestionMapperTests.question : "null"
        let json = """
        [{
            "desktopSessionId": "local_a947cdc4-d8c5-4a59-9673-216a97ff4b37",
            "cliSessionId": "f1b47182-ee94-4347-ac26-2e29cd149a27",
            "label": "Home page: stories per category widget",
            "cwd": "/Users/trungluong/01_Project/ssv-shared",
            "lastActiveTs": \(now - ageSeconds),
            "openUrl": "claude://code/continue?session=local_a947cdc4-d8c5-4a59-9673-216a97ff4b37",
            "wrapUpQuestion": \(question)
        }]
        """
        return try #require(try decodeSleeping(json).first)
    }

    @Test func sleepingSessionWithWrapUpPromotesToNeedsYouWithRedAnswerAndWakeRoute() throws {
        let row = try Self.sleepingRow()
        #expect(row.section == .needsYou)
        #expect(row.isSleepingSession)
        #expect(row.isWaitingOnYou)
        #expect(row.messagesViaWake)
        #expect(row.rowId == "f1b47182-ee94-4347-ac26-2e29cd149a27")
        #expect(row.statusText == "Start building DATA-314 with slice 1?")
        #expect(MessageRoute(agent: row) == .wake)
        let first = try #require(RowButtons.available(for: row).first)
        #expect(first.button == .message && first.answersWrapUp && first.isBlockedAction && first.label == "Answer")
    }

    @Test func sleepingSessionWithoutWrapUpStaysInSleeping() throws {
        let row = try Self.sleepingRow(withQuestion: false)
        #expect(row.section == .sleeping)
        #expect(row.isSleepingSession)
        #expect(!row.messagesViaWake)
        #expect(row.wrapUpQuestion == nil)
        #expect(MessageRoute(agent: row) == nil)
    }

    @Test func aSleepingQuestionIsNeverAgedOutBySleepingWindow() throws {
        // An old question stays answerable (the dashboard files it in Older questions); plain sleepers age out.
        let recent = try Self.sleepingRow(ageSeconds: 3_600)
        let old = try Self.sleepingRow(ageSeconds: 10 * 86_400)
        let plainOld = try Self.sleepingRow(ageSeconds: 10 * 86_400, withQuestion: false)
        let settings = AgentListSettings.standard // sleepingListDays = 3, sleepingSearchDays = 7
        #expect(settings.applying(to: [recent, old, plainOld], isSearching: false).map(\.id) == [recent.id, old.id])
    }

    @Test func pressingWrapUpActionOnSleepingRowConfirmsWakeThenSends() async throws {
        let model = MessageCardModel(sentLabelSeconds: 6, loadSessionContext: { _ in .empty })
        let source = MessageFakeSource()
        model.statusSource = source
        let row = try Self.sleepingRow()
        #expect(model.open(row))
        #expect(model.card?.route == .wake)
        #expect(model.card?.routeCaption == MessageRoute.wakeCaption)
        let action = try #require(model.card?.wrapUpQuestion?.actions.first)

        // First press sends unconfirmed -> dashboard asks to confirm the wake.
        model.pressWrapUpAction(action)
        await source.waitForRequests(1)
        #expect(source.sent == [.init(rowId: "f1b47182-ee94-4347-ac26-2e29cd149a27", text: "Start DATA-314 slice 1 now.", confirmed: false)])
        source.reply(.needsConfirmation(reason: "session is asleep"))
        await waitUntil { model.card?.isConfirming == true }
        #expect(model.card?.sendTitle == "Wake & send")
        #expect(model.card?.confirmText == MessageCard.wakeConfirmText)

        // Second press on the same action (or Wake & send) confirms and wakes.
        model.pressWrapUpAction(action)
        await source.waitForRequests(2)
        #expect(source.sent.last == .init(rowId: "f1b47182-ee94-4347-ac26-2e29cd149a27", text: "Start DATA-314 slice 1 now.", confirmed: true))
        source.reply(.sent(queued: false))
        await waitUntil { !model.isOpen }
    }
}
