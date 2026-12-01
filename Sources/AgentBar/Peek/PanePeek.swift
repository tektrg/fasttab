import Foundation

/// The peek at one agent's pane screen: who it is about and what it shows. A status-only row
/// (Claude Desktop / CLI outside herdr, `AgentHost`) has no pane: its peek is the latest message
/// from the session transcript instead.
struct PanePeek: Equatable {
    static let endedAgentMessage = "No live screen for an ended agent."
    static let noLatestMessage = "No pane to read, and no recent message in this session's transcript on this Mac."
    static let blankScreenMessage = "The pane's screen is blank right now."
    static let noSourceMessage = "No status dashboard to read from."

    enum Content: Equatable {
        /// Waiting on the dashboard (the read takes a couple of seconds).
        case loading
        case screen(lines: [String], readAt: Date)
        /// A status-only row: its transcript is being read.
        case loadingLatestMessage
        /// A status-only row: the agent's latest message (markdown).
        case latestMessage(String)
        /// Plain-English reason there is nothing to show.
        case unavailable(String)
    }

    /// The peek's two tabs (2026-11-14): the agent's last message first, the raw pane screen second.
    enum Tab: Equatable, CaseIterable {
        case lastMessage, terminal
        var title: String { self == .lastMessage ? "Last message" : "Terminal" }
    }

    /// What the Last message tab shows when the peeked agent is waiting on a question
    /// (mirrors `AnswerCardView`: multi-question form, single question, or loading preview).
    enum Question: Equatable {
        case single(AnswerableQuestion)
        case form(PendingQuestionForm)
        case loading(QuestionIdentity?)
    }

    static let noTranscriptMessage = "No Claude session transcript for this agent on this Mac."
    static let noTerminalMessage = "No terminal: this session runs outside herdr."

    let agentID: String
    let label: String
    let projectName: String?
    /// The Terminal tab: the pane screen (a status-only row: its latest message, the old single-view peek).
    var content: Content
    /// The Last message tab: `.loadingLatestMessage` / `.latestMessage` / `.unavailable`.
    var message: Content = .loadingLatestMessage
    /// Multi-question form loaded from the transcript (or dashboard) while peeking a blocked agent.
    var form: PendingQuestionForm? = nil
    var tab: Tab = .lastMessage

    var lastMessageForSection: AnswerCard.Message {
        switch message {
        case .latestMessage(let text): .text(text)
        case .unavailable: .none
        default: .loading
        }
    }

    static func question(for agent: AgentSnapshot?, form: PendingQuestionForm?) -> Question? {
        guard let agent else { return nil }
        if let request = agent.hookRequest,
           request.questions.count >= PendingQuestionForm.minimumQuestionCount,
           case .question? = agent.blockedOnYou {
            return .form(PendingQuestionForm(toolUseId: "hook:\(request.requestId)", questions: request.questions))
        }
        switch agent.blockedOnYou {
        case .question(let question):
            if let form,
               form.questions.count >= PendingQuestionForm.minimumQuestionCount,
               form.indexOfQuestion(matching: question.question) != nil {
                return .form(form)
            }
            return .single(question)
        case .questionLoading(let identity):
            if let form,
               form.questions.count >= PendingQuestionForm.minimumQuestionCount,
               identity == nil || form.indexOfQuestion(matching: identity!.question) != nil {
                return .form(form)
            }
            return .loading(identity)
        case .questionNotAnswerable, .permission, .permissionReview, nil:
            return nil
        }
    }

    /// The dashboard's answer, cleaned for display.
    static func content(from result: PaneScreenResult) -> Content {
        switch result {
        case .failure(let reason):
            return .unavailable(reason)
        case .screen(let rawLines, let readAt):
            let lines = PaneScreenText.cleaned(rawLines)
            return lines.isEmpty ? .unavailable(blankScreenMessage) : .screen(lines: lines, readAt: readAt)
        }
    }

    static func content(fromLatestMessage message: String?) -> Content {
        guard let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .unavailable(noLatestMessage)
        }
        return .latestMessage(message)
    }
}
