import Foundation

/// `screenDraft` (agent row) / `draft` (needs-you entry): text the owner typed into a Claude pane's input box
/// and never sent (`classify_pane.parse_composer_draft`). The dashboard files such a row under Needs you with
/// reason "typing" and answer mode "draft"; AgentBar only renders that decision.
struct DashboardScreenDraft: Decodable {
    let text: String?
    let rows: Int?
    let collapsed: Bool?
    let truncated: Bool?
    let turnRunning: Bool?

    private enum CodingKeys: String, CodingKey { case text, rows, collapsed, truncated, turnRunning }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = container.lenient(.text)
        rows = container.lenient(.rows)
        collapsed = container.lenient(.collapsed)
        truncated = container.lenient(.truncated)
        turnRunning = container.lenient(.turnRunning)
    }
}

/// An unsent draft as the dashboard read it. `text` is kept byte-for-byte: Submit / Replace & send echo it
/// back (`draft`) and the dashboard refuses (`draft-changed`) unless the box still holds exactly that.
struct ScreenDraft: Equatable, Sendable {
    /// The dashboard's `answerMode` for a row whose answer is its unsent draft.
    static let answerMode = "draft"
    /// The dashboard's `reason` / needs-you `kind` for such a row.
    static let reason = "typing"

    let text: String
    let rows: Int
    /// Part of the draft is a collapsed paste ("[Pasted text #1 …]"): Replace & send cannot include it.
    let collapsed: Bool
    /// The box held more than the dashboard read.
    let truncated: Bool
    /// The agent's turn is still running: the dashboard refuses sends until it ends.
    let turnRunning: Bool

    init(text: String, rows: Int = 1, collapsed: Bool = false, truncated: Bool = false, turnRunning: Bool = false) {
        self.text = text
        self.rows = rows
        self.collapsed = collapsed
        self.truncated = truncated
        self.turnRunning = turnRunning
    }

    /// Nil without a non-empty text: nothing to submit or replace.
    init?(_ wire: DashboardScreenDraft?) {
        guard let wire, let text = wire.text, !text.isEmpty else { return nil }
        self.init(
            text: text, rows: wire.rows ?? 1, collapsed: wire.collapsed ?? false,
            truncated: wire.truncated ?? false, turnRunning: wire.turnRunning ?? false
        )
    }
}
