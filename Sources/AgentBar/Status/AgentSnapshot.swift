import Foundation

/// One row of the switcher: a live agent pane, or a recently ended session.
struct AgentSnapshot: Identifiable, Equatable, Sendable {
    /// Session id when the agent has one, else the pane id. Stable across
    /// updates, so it is safe to key frecency and selection on.
    let id: String
    /// Tab label chosen by the user (what they recognise the agent by).
    let label: String
    /// Repo/folder name derived from `cwd`; nil when the cwd is unknown.
    let projectName: String?
    let cwd: String?
    /// herdr pane id, e.g. "w6:pX". Nil for ended rows that never had one.
    let paneId: String?
    /// The dashboard's section for the row (`needs_you_sections.py`). A Park pressed here shows at once
    /// (`TriageState.applying`) until the dashboard's own reading catches up.
    private(set) var section: AgentSection
    /// Short, single-line description of what the agent is doing / asking.
    private(set) var statusText: String
    /// Seconds the agent has been in its current status, as of the server's
    /// clock at fetch time. Nil when unknown. UI may add `now - fetchedAt`.
    let secondsInStatus: TimeInterval?
    /// Remote (Air) panes: seconds since the dashboard saw the pane's screen change (dashboard
    /// `screenActivitySec`, ~15s granularity); nil when unseen or for any other row. Ranking only — never
    /// status, sounds or `hasHookData`. Read it through `activitySeconds`.
    var screenActivitySeconds: TimeInterval? = nil
    let hasUnpushedCommits: Bool
    /// The dashboard's marker text, e.g. "3 ahead — not pushed".
    let unpushedText: String?
    /// Text to match a search query against besides label/project: the
    /// pending question, else the last screen line.
    let promptExcerpt: String?
    /// False for ended rows and anything without a live pane.
    let canFocus: Bool
    /// False for non-Claude panes (plain shells, other CLIs) and for Claude panes on another machine (the
    /// hook cache is this Mac's only): their section is read off the screen. "Is it Claude?" is `isClaude`.
    let hasHookData: Bool
    /// herdr tab id ("w6:t2"; a remote row's comes without its machine). Search only (`PaneIdSearch`).
    var tabId: String? = nil
    /// The dashboard's row id (the session id): what stop/close are addressed to.
    /// Nil when the dashboard gave none.
    var rowId: String? = nil
    /// The Claude session id (locates its transcript); nil for opencode and plain shells.
    var sessionId: String? = nil
    /// Server-resolved Stop/Close availability. On an ended row, Close is
    /// enabled while the stopped agent's pane is still open.
    var actions: AgentActions = .none
    /// What the dashboard says the agent is blocked on, if it is blocked on a
    /// question or permission box. See `blockedOnYou` for what the list shows.
    var blocker: AgentBlocker? = nil
    /// herdr pane, or a status-only Claude Desktop / CLI session (no pane: no Answer, Message,
    /// Done, peek-at-screen; Enter opens Claude.app for a desktop session). See `AgentHost`.
    var host: AgentHost = .herdr
    /// A status-only session's prompt held by the dashboard's hook bridge: what its Answer / Review card
    /// shows and answers by id (no pane read). Nil for herdr rows, and when nothing is waiting.
    var hookRequest: HookRequest? = nil
    /// A status-only session that takes a message through its peer inbox right now (dashboard
    /// `messageVia: "inbox"`, and not waiting on a prompt). See `MessageRoute`.
    var messagesViaInbox: Bool = false
    /// A sleeping Claude Desktop session whose reply wakes it in Claude.app before delivering via
    /// its inbox (`desktop_wake.py`). See `MessageRoute.wake`.
    var messagesViaWake: Bool = false
    /// True for rows mapped from `computed.sleepingSessions`, even when promoted to `.needsYou`
    /// by a pending `wrapUpQuestion`, so `AgentListSettings`'s sleeping window still bounds them.
    var isSleepingSession: Bool = false
    /// A herdr row the dashboard says it types messages into (`messageVia: "pane"`). Lets a pane row
    /// with no hook data (a Claude agent on another machine, e.g. the Air) take a message; the
    /// dashboard's `messageRefusal` still has the last word. See `RowButtons.messageRoute`.
    var messagesViaPane: Bool = false
    /// "opencode" | "codex" for a herdr row of that tool with fresh exact status (dashboard `agentKind`); nil for
    /// Claude. Such a row takes a message as a plain prompt: no `/compact` / `/clear`, no leading `/` or `!`.
    var messageTool: String? = nil
    /// The dashboard's reason it would refuse a message to this row (`messageRefusal`); nil = it would not.
    var messageRefusal: String? = nil
    /// The dashboard says this agent can Read an image attached from this Mac (`acceptsImages`): false for an
    /// agent on another machine (e.g. the Air), whose Message card then takes no images. Absent = true.
    var acceptsImages: Bool = true
    /// herdr's tool for a herdr row (dashboard `agentKind`: "claude" | "opencode" | "codex" | …); nil for a
    /// status-only row, an ended/sleeping row, or an older dashboard. See `isClaude`.
    var agentKind: String? = nil
    /// The dashboard says this agent is waiting on the user's answer (its Needs-you list, or a screen
    /// that needs a human) — `LiveAgentMapper`'s `hasPrompt`. Unlike `blocker` it does not mean there
    /// is an Answer/Review card: a Claude Desktop / CLI session waiting without a held hook request has
    /// this but no blocker. Ranking only — see `isWaitingOnYou`.
    var awaitsPrompt: Bool = false
    /// A Claude Desktop session whose turn ended on a question (its wrap_up box): the message card shows the ask
    /// with one button per action. Nil otherwise. See `WrapUpQuestion`.
    var wrapUpQuestion: WrapUpQuestion? = nil
    /// The pane shows a Claude account wall (dashboard `limitWall`): the row gets a "limit" tag and,
    /// on a herdr pane, "Resume on next account" in its ⋯ menu.
    var limitWall: Bool = false
    /// The session's Claude account id (dashboard `account`: an `accounts.json` id or "default"); nil = unknown.
    var account: String? = nil
    /// `account` as the user named it (`/api/accounts` label), filled in by `DashboardStatusSource`; nil = no tag.
    var accountLabel: String? = nil
    /// The dashboard's stable identity for the row (`machine|project|label`): what Park / Unpark send
    /// (`POST /api/parked`). Nil from an older dashboard (Park then stays on this Mac).
    var pinKey: String? = nil
    /// Whether the row is in the dashboard's shared pin list (`AgentPins.marked`): what its ⋯ menu offers
    /// (Pin / Unpin) and its pin glyph. `.unavailable` from a dashboard without pins.
    var pinStatus: PinStatus = .unavailable
    /// Why the dashboard says it waits ("permission" | "question" | "turn-end-question" | "login" | "waiting").
    var waitReason: String? = nil
    /// The dashboard's place for the row inside its waiting section (0 = first); nil keeps the given order.
    var waitOrder: Int? = nil
    /// A "typing" row (dashboard `answerMode: "draft"`): the unsent text in its input box, answered by Submit draft /
    /// Replace & send (`DraftCard`); a "suggested" row: Claude's suggested next message (`suggested`), answered by
    /// Send suggestion / Edit & send. Nil for every other row.
    var screenDraft: ScreenDraft? = nil
    /// The agent's last message as the dashboard read it (needs-you `lastMessage`): the card's fallback when the
    /// transcript gives none. Nil when not sent.
    var dashboardLastMessage: String? = nil

    /// The row shows the Typing chip and answers with its draft: the dashboard filed it waiting on the user with one.
    var isTypingDraft: Bool { screenDraft.map { !$0.suggested } == true && section.asksTheUser }

    /// The row shows the Suggested chip and offers Claude's suggested next message (Send suggestion / Edit & send):
    /// the dashboard filed it under Suggested. An offer, never a question (`asksTheUser` stays false).
    var isSuggestion: Bool { screenDraft?.suggested == true && section == .suggested }

    /// The message card opens on the row's draft (`DraftCard`): a Typing row's unsent text or a Suggested row's offer.
    var answersWithDraftCard: Bool { isTypingDraft || isSuggestion }

    /// How long ago the agent itself last did something: `secondsInStatus` (hook / needs-you clock), else the
    /// screen-change clock a hook-less remote pane has. Nil = unknown (ranks oldest). Mirrors the dashboard's
    /// `personas.row_activity_sec`.
    var activitySeconds: TimeInterval? { secondsInStatus ?? screenActivitySeconds }

    /// The blocker while the row sits in Needs you. Parking sets a row aside, and
    /// with it the Blocked badge, the answer action and the top-of-section spot.
    var blockedOnYou: AgentBlocker? {
        section.asksTheUser ? blocker : nil
    }

    /// Ranks the row in the top "waiting on you" tier (`AgentRanking`, `AgentListGrouping`): blocked on
    /// an answerable prompt, or waiting on the user without one. Parked rows never do (same as
    /// `blockedOnYou`). Buttons, corner card and sounds keep keying on `blockedOnYou` alone.
    /// What the user is being asked right now, as an identity for "announce once" (corner tab pop-up, sound):
    /// a blocker (question or permission box) is the agent itself; a Claude Desktop end-of-turn question
    /// (wrap_up, no blocker) is the agent plus its ask, so a later, different question announces again.
    /// Nil when nothing is being asked.
    var pendingQuestionKey: String? {
        if blocker != nil { return id }
        guard section.asksTheUser, let wrapUpQuestion else { return nil }
        return "\(id)\nwrapUp\n\(wrapUpQuestion.ask)"
    }

    /// Blocked on the user, or its turn ended on a question: treated alike by the corner tab and the sound.
    var asksTheUser: Bool { pendingQuestionKey != nil }

    var isWaitingOnYou: Bool {
        section.asksTheUser && (blocker != nil || awaitsPrompt)
    }

    /// A Claude agent: herdr says `claude` (hook data or not — an Air pane never has any), or a status-only
    /// Desktop/CLI session. Antigravity is never Claude. With no kind (older dashboard, ended/sleeping rows)
    /// hook data stands in, as before.
    var isClaude: Bool {
        switch host {
        case .herdr:
            if let agentKind { return agentKind == "claude" }
            return hasHookData
        case .claudeDesktop, .claudeCLI:
            return true
        case .antigravity:
            return false
        }
    }

    /// A non-Claude pane whose status is only a screen guess (a plain shell; OpenCode/Codex without its
    /// plugin/hook): setting "Show non-Claude panes" hides it and the list dims it. A Claude agent on another
    /// machine and an OpenCode/Codex pane with exact status are first-class.
    var isBestGuessNonClaudePane: Bool { !isClaude && !hasHookData }

    /// The same agent shown under another section.
    func placed(in newSection: AgentSection) -> AgentSnapshot {
        var copy = self
        copy.section = newSection
        return copy
    }
}

extension AgentSnapshot {
    /// The same row with a different status line (`RecapExpander` puts a squeezed recap back whole).
    func withStatusText(_ text: String) -> AgentSnapshot {
        var copy = self
        copy.statusText = text
        return copy
    }
}
