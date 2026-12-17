import Foundation

/// Maps the dashboard's live agent rows into `AgentSnapshot`s, each in the section the dashboard filed it in
/// (`section`, its one needs-you rule `needs_you_sections.py`, shared with the web app). Nothing is re-decided here.
enum LiveAgentMapper {
    /// Safety cap only: the detail screens show the status line in full, so this just bounds a runaway screen line.
    static let statusTextMaxLength = 600
    static let promptExcerptMaxLength = 300

    static func map(
        agents: [DashboardAgent],
        needsYou: [DashboardNeedsYou],
        board: BoardIndex
    ) -> [AgentSnapshot] {
        let needsYouIndex = NeedsYouIndex(needsYou)
        let snapshots = agents.compactMap { snapshot(for: $0, needsYouIndex: needsYouIndex, board: board) }
        // Sections in display order; inside a waiting section the dashboard's order (`order`), else the given one.
        return snapshots.enumerated()
            .sorted { ($0.element.section, $0.element.waitOrder ?? Int.max, $0.offset)
                < ($1.element.section, $1.element.waitOrder ?? Int.max, $1.offset) }
            .map(\.element)
    }

    /// The dashboard's question/blocked/typing/suggested entries: herdr ones by pane, status-only (pane-less)
    /// ones by Claude session id.
    private struct NeedsYouIndex {
        var byPaneId: [String: DashboardNeedsYou] = [:]
        var bySessionId: [String: DashboardNeedsYou] = [:]

        init(_ entries: [DashboardNeedsYou]) {
            let kinds: Set<String> = ["question", "blocked", ScreenDraft.reason, ScreenDraft.suggestedReason]
            for entry in entries where entry.kind.map(kinds.contains) == true {
                if let paneId = nonEmpty(entry.paneId) {
                    if byPaneId[paneId] == nil { byPaneId[paneId] = entry }
                } else if let sessionId = nonEmpty(entry.agentSession), bySessionId[sessionId] == nil {
                    bySessionId[sessionId] = entry
                }
            }
        }

        func entry(paneId: String?, sessionId: String?) -> DashboardNeedsYou? {
            if let paneId { return byPaneId[paneId] }
            return sessionId.flatMap { bySessionId[$0] }
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        text.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The dashboard's section; an older dashboard (no `section`) files a row with a needs-you entry under
    /// Needs you and every other row under Working (no rule of AgentBar's own).
    /// The dashboard's `section`. A dashboard older than the needs-you rule sends none: then only what it
    /// said outright (an entry = waiting, a busy hook/screen = working), the rest finished.
    static func section(of agent: DashboardAgent, hasNeedsYouEntry: Bool) -> AgentSection {
        if let section = AgentSection(serverSection: agent.section) { return section }
        if hasNeedsYouEntry { return .needsYou }
        return agent.hookState == "working" || agent.screenState == "ACTIVE" ? .working : .finished
    }

    private static func snapshot(
        for agent: DashboardAgent,
        needsYouIndex: NeedsYouIndex,
        board: BoardIndex
    ) -> AgentSnapshot? {
        // Residue = a leftover hook file whose pane is gone; nothing to switch to.
        guard agent.residue != true else { return nil }
        let paneId = nonEmpty(agent.paneId)
        let sessionId = nonEmpty(agent.agentSession)
        // A herdr row needs its pane; a status-only row (Claude Desktop / CLI) needs its session id,
        // which is its identity. An unknown `source` is kept only as a herdr pane.
        let host = AgentHost(source: agent.source, openUrl: agent.openUrl, tmuxTarget: agent.tmuxTarget)
            ?? (paneId == nil ? nil : .herdr)
        guard let host, let id = host.isHerdr ? paneId.map({ sessionId ?? $0 }) : sessionId else { return nil }
        let needsYouEntry = needsYouIndex.entry(paneId: host.isHerdr ? paneId : nil, sessionId: sessionId)
        // A "suggested" entry is an offer (Claude's suggested next message), not a question: it carries the
        // suggestion, its order and its clock, but never a prompt, blocker or question.
        let isSuggestion = needsYouEntry?.kind == ScreenDraft.suggestedReason
        let promptEntry = isSuggestion ? nil : needsYouEntry
        // A needs-you entry = the dashboard says it waits on the user's answer.
        let hasPrompt = promptEntry != nil
        let section = Self.section(of: agent, hasNeedsYouEntry: hasPrompt)
        let pushText = board.unpushedText(rowId: agent.rowId, paneId: paneId)
        // A row in Needs you whose prompt the hook bridge holds (any host: a herdr pane scrolled away from
        // its picker included) answers through it; a herdr row without one keeps its screen path.
        let hookRequest = promptEntry == nil
            ? nil : HookRequest(promptEntry?.hookRequest) ?? HookRequest(agent.hookRequest)
        // No hook request: the question as read from the transcript, shown but not answerable here.
        let transcriptQuestion = host.isHerdr || promptEntry == nil || hookRequest != nil
            ? nil : promptEntry?.transcriptQuestion ?? agent.transcriptQuestion
        // The turn ended on a question (Claude Desktop wrap_up): answered by a plain inbox message.
        let wrapUpQuestion = host.isHerdr || promptEntry == nil || hookRequest != nil
            ? nil : WrapUpQuestion(promptEntry?.wrapUpQuestion) ?? WrapUpQuestion(agent.wrapUpQuestion)
        let askedHeader = hookRequest?.questions.first?.header ?? transcriptQuestion?.header
        let askedQuestion = hookRequest?.questions.first?.question ?? transcriptQuestion?.question ?? wrapUpQuestion?.ask
        let questionText = StatusTextCleaner.singleLine(
            agent.screenQuestion?.question ?? askedQuestion, maxLength: promptExcerptMaxLength
        )
        let screenSignal = StatusTextCleaner.singleLine(agent.screenSignal, maxLength: statusTextMaxLength)
        // A "typing" row: the dashboard says its answer is its unsent draft (`answerMode: "draft"`); a row filed
        // under Suggested answers the same way with Claude's suggestion (entry `draft`, else `screenSuggestion`).
        let answersWithDraft = (needsYouEntry?.answerMode ?? agent.answerMode) == ScreenDraft.answerMode
        let offersSuggestion = isSuggestion || section == .suggested || agent.reason == ScreenDraft.suggestedReason
        let screenDraft: ScreenDraft? = !answersWithDraft || !host.isHerdr ? nil
            : offersSuggestion
            ? ScreenDraft(needsYouEntry?.draft, suggested: true) ?? ScreenDraft(agent.screenSuggestion, suggested: true)
            : ScreenDraft(needsYouEntry?.draft, suggested: false) ?? ScreenDraft(agent.screenDraft, suggested: false)
        var snapshot = AgentSnapshot(
            id: id,
            label: agent.label ?? "",
            projectName: ProjectNameResolver.projectName(fromCwd: agent.cwd),
            cwd: agent.cwd,
            paneId: host.isHerdr ? paneId : nil,
            section: section,
            statusText: statusText(
                section: section, hasPrompt: hasPrompt, agent: agent, needsYouEntry: needsYouEntry,
                screenSignal: screenSignal, askedHeader: askedHeader, askedQuestion: askedQuestion
            ),
            secondsInStatus: needsYouEntry?.sinceSec ?? agent.hookSinceSec,
            screenActivitySeconds: agent.screenActivitySec,
            hasUnpushedCommits: pushText != nil,
            unpushedText: pushText,
            promptExcerpt: questionText ?? StatusTextCleaner.singleLine(agent.screenSignal, maxLength: promptExcerptMaxLength),
            canFocus: true,
            hasHookData: agent.hasHookData ?? false,
            tabId: host.isHerdr ? agent.tabId : nil,
            rowId: agent.rowId,
            sessionId: sessionId,
            // Status-only rows: the dashboard refuses stop/close on them; never offer Done.
            actions: host.isHerdr ? AgentActions(decoded: agent.actions, fallback: .unknown) : .none,
            // A hook request wins over the screen (Answer / Review work on it, no pane read). Without one a
            // herdr row uses its screen blocker; an Antigravity row waiting on ask_question / ask_permission
            // surfaces as a blocker so the corner tab, arrival sound, and red Open in Antigravity button fire.
            blocker: hookRequest?.blocker ?? Self.nonHookBlocker(for: host, needsYouEntry: promptEntry, transcriptQuestion: transcriptQuestion),
            host: host,
            hookRequest: hookRequest,
            // A status-only session's needsYou entry = it is asking something: no message until answered —
            // unless the turn already ended on that question (wrap_up), where a message IS the answer.
            messagesViaInbox: !host.isHerdr && agent.messageVia == "inbox" && (promptEntry == nil || wrapUpQuestion != nil),
            messagesViaPane: host.isHerdr && agent.messageVia == "pane",
            messageTool: host.isHerdr ? Self.messageTool(forAgentKind: agent.agentKind) : nil,
            messageRefusal: agent.messageRefusal,
            acceptsImages: agent.acceptsImages ?? true,
            agentKind: host.isHerdr ? agent.agentKind : nil,
            awaitsPrompt: hasPrompt,
            wrapUpQuestion: wrapUpQuestion,
            limitWall: agent.limitWall ?? false,
            account: agent.account,
            pinKey: agent.pinKey,
            waitReason: agent.reason,
            waitOrder: needsYouEntry?.order
        )
        snapshot.screenDraft = screenDraft
        snapshot.dashboardLastMessage = needsYouEntry?.lastMessage.flatMap { $0.isEmpty ? nil : $0 }
        return snapshot
    }

    /// OpenCode, Codex, and Antigravity CLI rows are messaged as a plain prompt (see `MessageRoute.toolPane`); everything else is Claude.
    private static func messageTool(forAgentKind kind: String?) -> String? {
        guard let kind, kind == "opencode" || kind == "codex" || kind == "antigravity" else { return nil }
        return kind
    }

    /// Non-hook blocker: herdr panes parse the screen; Antigravity rows waiting on `ask_question` /
    /// `ask_permission` become unanswerable blockers (triggering corner tab, sound, and red Open in Antigravity).
    private static func nonHookBlocker(
        for host: AgentHost,
        needsYouEntry: DashboardNeedsYou?,
        transcriptQuestion: DashboardTranscriptQuestion?
    ) -> AgentBlocker? {
        if host.isHerdr { return blocker(for: needsYouEntry) }
        if case .antigravity = host, needsYouEntry != nil {
            return transcriptQuestion != nil ? .questionNotAnswerable : .permission
        }
        return nil
    }

    /// A "question" row is answerable once its parsed picker has arrived (until
    /// then it is loading); a "blocked" row is a permission box (approvable once its parsed box has arrived) or an unconfirmed prompt.
    private static func blocker(for needsYouEntry: DashboardNeedsYou?) -> AgentBlocker? {
        switch needsYouEntry?.kind {
        case "question":
            if needsYouEntry?.question == nil { return .questionLoading(needsYouEntry?.questionPreview?.identity) }
            return AnswerableQuestion(needsYouEntry?.question).map(AgentBlocker.question) ?? .questionNotAnswerable
        case "blocked":
            return needsYouEntry?.permission?.prompt.map(AgentBlocker.permissionReview) ?? .permission
        default:
            return nil
        }
    }

    private static func statusText(
        section: AgentSection,
        hasPrompt: Bool,
        agent: DashboardAgent,
        needsYouEntry: DashboardNeedsYou?,
        screenSignal: String?,
        askedHeader: String?,
        askedQuestion: String?
    ) -> String {
        let hookReason = StatusTextCleaner.singleLine(agent.hookReason, maxLength: statusTextMaxLength)
        switch section {
        case .needsYou where hasPrompt, .olderQuestions where hasPrompt, .parked where hasPrompt:
            // The question (its title, then its text) is what is being asked. The dashboard's own
            // `detail` comes next: for a hook-preview question ("options loading")
            // it is fresher than the screen line, which is then stale. For a plain
            // permission prompt the screen line is the prompt itself (the hook
            // reason is only generic vendor copy) — same precedence as the dashboard.
            let title = StatusTextCleaner.singleLine(agent.screenQuestion?.title ?? askedHeader, maxLength: statusTextMaxLength)
            let question = StatusTextCleaner.singleLine(agent.screenQuestion?.question ?? askedQuestion, maxLength: statusTextMaxLength)
            let asked = [title, question].compactMap { $0 }.joined(separator: ": ")
            let detail = StatusTextCleaner.singleLine(needsYouEntry?.detail, maxLength: statusTextMaxLength)
            return (asked.isEmpty ? nil : asked) ?? detail ?? screenSignal ?? hookReason ?? "Waiting for your answer"
        case .working:
            return screenSignal ?? hookReason ?? "Working"
        case .suggested:
            // The dashboard's line ("suggested: <the suggestion>"), else the last screen line.
            return StatusTextCleaner.singleLine(needsYouEntry?.detail, maxLength: statusTextMaxLength)
                ?? screenSignal ?? hookReason ?? "Suggested"
        case .needsYou, .olderQuestions, .finished, .parked, .ended, .sleeping:
            // Finished or idle with no prompt: the last screen line / recap.
            return screenSignal ?? hookReason ?? "Idle"
        }
    }
}
