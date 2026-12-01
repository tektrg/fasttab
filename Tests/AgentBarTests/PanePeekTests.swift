import Foundation
import Testing
@testable import AgentBar

/// A status source whose screen reads stay pending until the test answers them.
private final class ScreenFakeSource: AgentStatusSource, @unchecked Sendable {
    let updates = AsyncStream<StatusSnapshot> { _ in }
    private let lock = NSLock()
    private var requested: [String] = []
    private var pending: [CheckedContinuation<PaneScreenResult, Never>] = []

    var requestedPaneIds: [String] { lock.withLock { requested } }
    var pendingCount: Int { lock.withLock { pending.count } }

    func focus(paneId: String) async -> FocusResult { .success }
    func answer(paneId: String, choice: AnswerChoice, question: QuestionIdentity) async -> AnswerResult { .failed("unused") }
    func perform(_ kind: SessionActionKind, rowId: String, confirmed: Bool) async -> SessionActionOutcome { .failed("unused") }

    func paneScreen(paneId: String) async -> PaneScreenResult {
        await withCheckedContinuation { continuation in
            lock.withLock {
                requested.append(paneId)
                pending.append(continuation)
            }
        }
    }

    func answerOldest(with result: PaneScreenResult) {
        let continuation = lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }
        continuation?.resume(returning: result)
    }
}

@MainActor
struct PanePeekTests {
    typealias F = AgentListFixtures

    private static let readAt = Date(timeIntervalSince1970: 1_800_000_100)

    /// "a" is blocked on something the panel does not read (terminal only), so the blocker
    /// probe (which reads the screens of needs-you rows) leaves it alone and only peeks read.
    private let snapshot = F.snapshot([
        F.agent("a", label: "alpha", project: "proj", section: .needsYou).withBlocker(.questionNotAnswerable),
        F.agent("b", label: "beta", section: .working),
        F.agent("noPane", label: "orphan", section: .working)
    ])

    private func makeRig() -> (model: AgentPanelModel, source: ScreenFakeSource) {
        let suite = "AgentBarTests.\(UUID().uuidString)"
        let model = AgentPanelModel(store: FrecencyStore(defaults: UserDefaults(suiteName: suite)!), now: { F.now })
        let source = ScreenFakeSource()
        model.statusSource = source
        model.receive(snapshot)
        return (model, source)
    }

    /// Lets the model's screen-read task run until it has issued its request.
    private func waitForRequests(_ source: ScreenFakeSource, count: Int) async {
        for _ in 0..<200 where source.pendingCount < count { await Task.yield() }
    }

    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    // MARK: - Opening

    @Test func spaceWithEmptySearchOpensALoadingPeekOnTheSelectedAgent() async {
        let (model, source) = makeRig()
        #expect(model.togglePeek())
        #expect(model.peek?.agentID == "a")
        #expect(model.peek?.label == "alpha")
        #expect(model.peek?.content == .loading)
        #expect(model.peek?.tab == .lastMessage)   // Last message is the default tab (2026-11-14)
        await waitForRequests(source, count: 1)
        #expect(source.requestedPaneIds == ["w1:a"])
    }

    @Test func spaceWithTextInTheSearchIsNotUsedSoTheFieldTypesIt() {
        let (model, _) = makeRig()
        model.query = "alp"
        #expect(model.togglePeek() == false)
        #expect(model.peek == nil)
    }

    @Test func spaceWithNothingSelectedDoesNothing() {
        let (model, _) = makeRig()
        model.receive(F.snapshot([], health: .down(reason: "x"), boardIsCurrent: false))
        #expect(model.togglePeek())   // still consumed: Space never types into an empty box
        #expect(model.peek == nil)
    }

    @Test func spaceTwiceReopensOnTheSameAgent() {
        let (model, _) = makeRig()
        #expect(model.togglePeek())
        #expect(model.togglePeek())
        #expect(model.togglePeek())
        #expect(model.peek?.agentID == "a")
    }

    @Test func anAgentWithoutAPaneShowsTheEndedMessageAndReadsNothing() async {
        let suite = "AgentBarTests.\(UUID().uuidString)"
        let model = AgentPanelModel(store: FrecencyStore(defaults: UserDefaults(suiteName: suite)!), now: { F.now })
        let source = ScreenFakeSource()
        model.statusSource = source
        var paneless = F.agent("ghost", label: "ghost", section: .working)
        paneless = AgentSnapshot(
            id: paneless.id, label: paneless.label, projectName: nil, cwd: nil, paneId: nil, section: .working,
            statusText: "", secondsInStatus: nil, hasUnpushedCommits: false, unpushedText: nil,
            promptExcerpt: nil, canFocus: true, hasHookData: true
        )
        model.receive(F.snapshot([paneless]))
        model.togglePeek()
        #expect(model.peek?.content == .unavailable(PanePeek.endedAgentMessage))
        await settle()
        #expect(source.requestedPaneIds.isEmpty)
    }

    @Test func aStatusOnlyRowPeeksAtItsLatestMessageNotAPane() async {
        let suite = "AgentBarTests.\(UUID().uuidString)"
        let model = AgentPanelModel(
            store: FrecencyStore(defaults: UserDefaults(suiteName: suite)!),
            loadPeekMessage: { sessionId in SessionContext(latestMessage: "done with \(sessionId)", planFile: nil) },
            now: { F.now }
        )
        let source = ScreenFakeSource()
        model.statusSource = source
        model.receive(F.snapshot([StatusOnlyFixtures.desktopAgent("d")]))
        model.togglePeek()
        #expect(model.peek?.content == .loadingLatestMessage)
        await settle()
        #expect(model.peek?.content == .latestMessage("done with d"))
        #expect(source.requestedPaneIds.isEmpty)   // no pane read, and the blocker probe left it alone too
    }

    @Test func aStatusOnlyRowWithNoMessageSaysSo() async {
        let suite = "AgentBarTests.\(UUID().uuidString)"
        let model = AgentPanelModel(
            store: FrecencyStore(defaults: UserDefaults(suiteName: suite)!),
            loadPeekMessage: { _ in .empty },
            now: { F.now }
        )
        model.receive(F.snapshot([StatusOnlyFixtures.desktopAgent("d")]))
        model.togglePeek()
        await settle()
        #expect(model.peek?.content == .unavailable(PanePeek.noLatestMessage))
    }

    @Test func withoutAStatusSourceThePeekSaysSo() {
        let (model, _) = makeRig()
        model.statusSource = nil
        model.togglePeek()
        #expect(model.peek?.content == .unavailable(PanePeek.noSourceMessage))
    }

    // MARK: - Results

    @Test func loadingBecomesTheCleanedScreen() async {
        let (model, source) = makeRig()
        model.togglePeek()
        await waitForRequests(source, count: 1)
        source.answerOldest(with: .screen(lines: ["\u{1B}[31mhello\u{1B}[0m", "", ""], readAt: Self.readAt))
        await settle()
        #expect(model.peek?.content == .screen(lines: ["hello"], readAt: Self.readAt))
    }

    @Test func aFailureBecomesAPlainMessage() async {
        let (model, source) = makeRig()
        model.togglePeek()
        await waitForRequests(source, count: 1)
        source.answerOldest(with: .failure("Can't reach the status dashboard."))
        await settle()
        #expect(model.peek?.content == .unavailable("Can't reach the status dashboard."))
    }

    @Test func aBlankScreenBecomesAMessageNotABlankPanel() async {
        let (model, source) = makeRig()
        model.togglePeek()
        await waitForRequests(source, count: 1)
        source.answerOldest(with: .screen(lines: ["  ", ""], readAt: Self.readAt))
        await settle()
        #expect(model.peek?.content == .unavailable(PanePeek.blankScreenMessage))
    }

    // MARK: - Closing and stale results

    @Test func spaceAgainClosesThePeek() async {
        let (model, source) = makeRig()
        model.togglePeek()
        await waitForRequests(source, count: 1)
        #expect(model.togglePeek())
        #expect(model.peek == nil)
    }

    @Test func aResultArrivingAfterClosingIsIgnored() async {
        let (model, source) = makeRig()
        model.togglePeek()
        await waitForRequests(source, count: 1)
        model.closePeek()
        source.answerOldest(with: .screen(lines: ["late"], readAt: Self.readAt))
        await settle()
        #expect(model.peek == nil)
    }

    @Test func aResultForAnAgentTheSelectionMovedAwayFromIsIgnored() async {
        let (model, source) = makeRig()
        model.togglePeek()
        await waitForRequests(source, count: 1)
        model.moveSelection(by: 1)
        #expect(model.peek == nil)
        source.answerOldest(with: .screen(lines: ["stale"], readAt: Self.readAt))
        await settle()
        #expect(model.peek == nil)
    }

    @Test func aStaleResultNeverLandsOnANewerPeek() async {
        let (model, source) = makeRig()
        model.togglePeek()                       // alpha, request 1
        await waitForRequests(source, count: 1)
        model.moveSelection(by: 1)               // closes it
        model.togglePeek()                       // beta, request 2
        await waitForRequests(source, count: 2)
        source.answerOldest(with: .screen(lines: ["from alpha"], readAt: Self.readAt))
        await settle()
        #expect(model.peek?.content == .loading)
        source.answerOldest(with: .screen(lines: ["from beta"], readAt: Self.readAt))
        await settle()
        #expect(model.peek?.content == .screen(lines: ["from beta"], readAt: Self.readAt))
        #expect(model.peek?.agentID == "b")
    }

    @Test func movingTheSelectionTypingHoverReopenAndANewDashboardAllClosePeek() {
        let (model, _) = makeRig()
        model.togglePeek()
        model.moveSelection(by: 1)
        #expect(model.peek == nil)

        model.togglePeek()
        model.select(agentID: "a")
        #expect(model.peek == nil)

        model.togglePeek()
        model.query = "b"
        #expect(model.peek == nil)

        model.query = ""
        model.togglePeek()
        model.resetForShow()
        #expect(model.peek == nil)

        model.togglePeek()
        model.useDashboard(address: "127.0.0.1:9")
        #expect(model.peek == nil)
    }

    @Test func hoveringTheAlreadySelectedRowKeepsThePeek() {
        let (model, _) = makeRig()
        model.togglePeek()
        model.select(agentID: "a")
        #expect(model.peek != nil)
    }

    @Test func aRefreshKeepsThePeekWhileTheAgentStaysSelectedElseClosesIt() {
        let (model, _) = makeRig()
        model.togglePeek()
        model.receive(snapshot)
        #expect(model.peek != nil)
        model.receive(F.snapshot([F.agent("b", section: .working)]))
        #expect(model.peek == nil)
    }

    // MARK: - No polling

    @Test func onePeekIsExactlyOneScreenRequestEvenAsFeedUpdatesArrive() async {
        let (model, source) = makeRig()
        model.togglePeek()
        await waitForRequests(source, count: 1)
        for _ in 0..<5 { model.receive(snapshot) }
        source.answerOldest(with: .screen(lines: ["x"], readAt: Self.readAt))
        await settle()
        for _ in 0..<5 { model.receive(snapshot) }
        await settle()
        #expect(source.requestedPaneIds == ["w1:a"])
    }

    // MARK: - Questions in Peek

    @Test func questionResolutionCoversSingleFormLoadingAndNonQuestions() throws {
        let q1 = FormQuestion(header: "H1", question: "First?", isMultiSelect: false, options: [.init(label: "A", description: "")])
        let q2 = FormQuestion(header: "H2", question: "Second?", isMultiSelect: false, options: [.init(label: "B", description: "")])
        let matchingForm = PendingQuestionForm(toolUseId: "t1", questions: [q1, q2])
        let unrelatedForm = PendingQuestionForm(toolUseId: "t2", questions: [
            FormQuestion(header: "Other", question: "Unrelated?", isMultiSelect: false, options: [.init(label: "X", description: "")]),
            q2,
        ])
        let single = AnswerableQuestion(
            title: "H1",
            question: "First?",
            isMultiSelect: false,
            options: [
                .init(index: 1, label: "A", description: "", isOther: false),
                .init(index: 2, label: "Other", description: "", isOther: true),
            ],
            context: nil
        )

        let working = F.agent("w", section: .working)
        #expect(PanePeek.question(for: working, form: matchingForm) == nil)
        #expect(PanePeek.question(for: nil, form: matchingForm) == nil)

        let asking = F.agent("q", section: .needsYou).withBlocker(.question(single))
        #expect(PanePeek.question(for: asking, form: nil) == .single(single))
        #expect(PanePeek.question(for: asking, form: unrelatedForm) == .single(single))
        #expect(PanePeek.question(for: asking, form: matchingForm) == .form(matchingForm))

        let id = QuestionIdentity(title: "H1", question: "First?")
        let loading = F.agent("l", section: .needsYou).withBlocker(.questionLoading(id))
        #expect(PanePeek.question(for: loading, form: nil) == .loading(id))
        #expect(PanePeek.question(for: loading, form: matchingForm) == .form(matchingForm))

        let hookJSON = """
        {"requestId":"req-1","kind":"question","toolName":"AskUserQuestion","questions":[
            {"header":"H1","question":"First?","multiSelect":false,"options":[{"label":"A","description":""}]},
            {"header":"H2","question":"Second?","multiSelect":false,"options":[{"label":"B","description":""}]}
        ]}
        """
        let hookReq = try #require(HookRequest(try JSONDecoder().decode(DashboardHookRequest.self, from: Data(hookJSON.utf8))))
        var hookAgent = F.agent("h", section: .needsYou).withBlocker(hookReq.blocker)
        hookAgent.hookRequest = hookReq
        #expect(PanePeek.question(for: hookAgent, form: nil) == .form(PendingQuestionForm(toolUseId: "hook:req-1", questions: [q1, q2])))
    }

    @Test func openingPeekOnQuestionLoadsPendingForm() async {
        let q1 = FormQuestion(header: "H1", question: "First?", isMultiSelect: false, options: [.init(label: "A", description: "")])
        let q2 = FormQuestion(header: "H2", question: "Second?", isMultiSelect: false, options: [.init(label: "B", description: "")])
        let form = PendingQuestionForm(toolUseId: "t1", questions: [q1, q2])
        let single = AnswerableQuestion(
            title: "H1",
            question: "First?",
            isMultiSelect: false,
            options: [
                .init(index: 1, label: "A", description: "", isOther: false),
                .init(index: 2, label: "Other", description: "", isOther: true),
            ],
            context: nil
        )
        let suite = "AgentBarTests.\(UUID().uuidString)"
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var lookups: [String] = []
            func append(_ id: String) { lock.withLock { lookups.append(id) } }
            var values: [String] { lock.withLock { lookups } }
        }
        let box = Box()
        let model = AgentPanelModel(
            store: FrecencyStore(defaults: UserDefaults(suiteName: suite)!),
            loadPeekForm: { sessionId in
                box.append(sessionId)
                return form
            },
            now: { F.now }
        )
        let source = ScreenFakeSource()
        model.statusSource = source
        var asking = F.agent("a", section: .needsYou).withBlocker(.question(single))
        asking.sessionId = "sess-1"
        model.receive(F.snapshot([asking, F.agent("b", section: .working)]))

        #expect(model.togglePeek())
        await settle()
        #expect(box.values == ["sess-1"])
        #expect(model.peek?.form == form)

        // Working row does not trigger a form lookup.
        model.togglePeek()
        model.select(agentID: "b")
        #expect(model.togglePeek())
        await settle()
        #expect(box.values == ["sess-1"])
        #expect(model.peek?.form == nil)
    }

    @Test func peekLastMessageForSectionMapsContent() {
        var peek = PanePeek(agentID: "a", label: "alpha", projectName: nil, content: .loading)
        #expect(peek.lastMessageForSection == .loading)
        peek.message = .latestMessage("Hello")
        #expect(peek.lastMessageForSection == .text("Hello"))
        peek.message = .unavailable("None")
        #expect(peek.lastMessageForSection == .none)
    }
}
