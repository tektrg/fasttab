import Foundation

/// `screenDraft` (agent row) / `draft` (needs-you entry): text the owner typed into a Claude pane's input box
/// and never sent (`classify_pane.parse_composer_draft`). The dashboard files such a row under Needs you with
/// reason "typing" and answer mode "draft"; AgentBar only renders that decision.
/// Same shape for `screenSuggestion` (agent row, `{text, turnRunning}`): Claude Code's after-turn suggested next
/// message in an idle pane's empty box, filed under Suggested; the needs-you entry's `draft` then says
/// `suggested: true`.
struct DashboardScreenDraft: Decodable {
    let text: String?
    let rows: Int?
    let collapsed: Bool?
    let truncated: Bool?
    let turnRunning: Bool?
    let suggested: Bool?

    private enum CodingKeys: String, CodingKey { case text, rows, collapsed, truncated, turnRunning, suggested }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = container.lenient(.text)
        rows = container.lenient(.rows)
        collapsed = container.lenient(.collapsed)
        truncated = container.lenient(.truncated)
        turnRunning = container.lenient(.turnRunning)
        suggested = container.lenient(.suggested)
    }
}

/// An unsent draft (or Claude's suggested next message, `suggested`) as the dashboard read it. `text` is kept
/// byte-for-byte: Submit / Replace & send (Send suggestion / Edit & send) echo it back (`draft`) and the dashboard
/// refuses (`draft-changed` / `suggestion-changed`) unless the box still holds exactly that.
struct ScreenDraft: Equatable, Sendable {
    /// The dashboard's `answerMode` for a row whose answer is its unsent draft (or its suggestion).
    static let answerMode = "draft"
    /// The dashboard's `reason` / needs-you `kind` for such a row.
    static let reason = "typing"
    /// The dashboard's `reason` / needs-you `kind` / `section` for a row offering Claude's suggested next message.
    static let suggestedReason = "suggested"

    let text: String
    let rows: Int
    /// Part of the draft is a collapsed paste ("[Pasted text #1 …]"): Replace & send cannot include it.
    let collapsed: Bool
    /// The box held more than the dashboard read.
    let truncated: Bool
    /// The agent's turn is still running: the dashboard refuses sends until it ends.
    let turnRunning: Bool
    /// Claude's suggested next message (dim placeholder in an empty box), not text the owner typed: sent with
    /// Send suggestion (Tab, Enter) / Edit & send, and the request says `suggested: true`.
    let suggested: Bool

    init(
        text: String, rows: Int = 1, collapsed: Bool = false, truncated: Bool = false, turnRunning: Bool = false,
        suggested: Bool = false
    ) {
        self.text = text
        self.rows = rows
        self.collapsed = collapsed
        self.truncated = truncated
        self.turnRunning = turnRunning
        self.suggested = suggested
    }

    /// Nil without a non-empty text: nothing to submit or replace. `suggested` (when given) wins over the wire's
    /// own flag: an agent row's `screenSuggestion` has none.
    init?(_ wire: DashboardScreenDraft?, suggested: Bool? = nil) {
        guard let wire, let text = wire.text, !text.isEmpty else { return nil }
        self.init(
            text: text, rows: wire.rows ?? 1, collapsed: wire.collapsed ?? false,
            truncated: wire.truncated ?? false, turnRunning: wire.turnRunning ?? false,
            suggested: suggested ?? wire.suggested ?? false
        )
    }
}
