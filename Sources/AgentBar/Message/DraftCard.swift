import Foundation

/// The draft part of the message card on a "typing" row (Needs you › Typing): the unsent text in the pane's
/// input box, in an editable box, with Submit draft (press Enter on the box's text as it is) and Replace & send
/// (clear the box, send the edited text). Pure state; `DraftCardModel` does the sending.
///
/// Phases: idle → sending → sent | failed(error) → (an edit) idle. One request at a time; nothing is ever
/// sent or retried on its own — every send is one press.
struct DraftCard: Equatable, Sendable {
    enum Mode: String, Equatable, Sendable {
        case submit
        case replace
    }

    enum Phase: Equatable, Sendable {
        case idle
        case sending(Mode)
        case sent
        case failed(String)
    }

    static let collapsedNote = "Part of this draft is a collapsed paste in the terminal — Replace & send will not include it."
    static let truncatedNote = "The draft is longer than the dashboard could read."
    static let turnRunningNote = "The agent is still working — the dashboard sends once its turn ends."

    let agentID: String
    let rowId: String
    /// The draft as the dashboard last sent it: echoed back byte-for-byte as `draft`.
    private(set) var draft: ScreenDraft
    /// The box's text (starts as the draft); what Replace & send sends.
    private(set) var editedText: String
    private(set) var phase: Phase = .idle

    init(agentID: String, rowId: String, draft: ScreenDraft) {
        self.agentID = agentID
        self.rowId = rowId
        self.draft = draft
        self.editedText = draft.text
    }

    // MARK: - Reading

    var isSending: Bool {
        if case .sending = phase { return true }
        return false
    }

    /// Idle or after a failure: a press may go.
    private var acceptsPress: Bool {
        switch phase {
        case .idle, .failed: true
        case .sending, .sent: false
        }
    }

    var canSubmit: Bool { acceptsPress }

    /// Replace & send needs some text to send.
    var canReplace: Bool { acceptsPress && !editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var canEdit: Bool { acceptsPress }

    var errorText: String? {
        if case .failed(let error) = phase { return error }
        return nil
    }

    /// The notes under the box, in order: the collapsed paste, a cut-off read, a running turn.
    var notes: [String] {
        var notes: [String] = []
        if draft.collapsed { notes.append(Self.collapsedNote) }
        if draft.truncated { notes.append(Self.truncatedNote) }
        if draft.turnRunning { notes.append(Self.turnRunningNote) }
        return notes
    }

    /// The request a press of `mode` sends, built from the card as it is now.
    func request(_ mode: Mode) -> DraftActionRequest {
        DraftActionRequest(
            rowId: rowId, actor: DashboardEndpoint.sessionActionActor, mode: mode.rawValue,
            draft: draft.text, text: mode == .replace ? editedText : nil
        )
    }

    // MARK: - Changing

    /// An edit of the box. Ignored while sending or once sent; clears an old error (it was about the last press).
    mutating func edit(_ text: String) {
        guard acceptsPress, text != editedText else { return }
        editedText = text
        if case .failed = phase { phase = .idle }
    }

    /// A press: the request to send, or nil when it may not go (already sending, sent, or nothing to replace with).
    mutating func begin(_ mode: Mode) -> DraftActionRequest? {
        guard mode == .submit ? canSubmit : canReplace else { return nil }
        phase = .sending(mode)
        return request(mode)
    }

    /// The dashboard's reply to the press in flight.
    mutating func finish(_ outcome: DraftActionOutcome) {
        guard isSending else { return }
        switch outcome {
        case .sent: phase = .sent
        case .refused(let error, _): phase = .failed(error)
        case .uncertain(let reason): phase = .failed(reason)
        }
    }

    /// The live row's draft. Followed only while idle and the box is untouched, so what a press echoes back is
    /// always what the card showed; otherwise the old one stays and the dashboard refuses (`draft-changed`).
    mutating func update(_ newDraft: ScreenDraft) {
        guard phase == .idle, newDraft != draft, editedText == draft.text else { return }
        draft = newDraft
        editedText = newDraft.text
    }
}

/// `POST /api/session/draft {rowId, actor, mode: submit|replace, draft, text?}`. `text` only for replace.
struct DraftActionRequest: Equatable, Sendable, Encodable {
    let rowId: String
    let actor: String
    let mode: String
    /// The draft exactly as received: the dashboard refuses unless the input box still holds it.
    let draft: String
    let text: String?
}

/// The dashboard's answer to a draft press.
enum DraftActionOutcome: Equatable, Sendable {
    /// `{ok: true, state: "sent", reason}`: the next status tick drops the row.
    case sent(reason: String?)
    /// `{ok: false, error, code}`: nothing was sent (codes: draft-changed, no-draft, working, prompt-open, login,
    /// not-cleared, not-landed, stuck, bad-text), or the dashboard could not be reached.
    case refused(error: String, code: String?)
    /// No clear reply (timeout, broken connection): the draft may have been sent. Never retried.
    case uncertain(String)
}
