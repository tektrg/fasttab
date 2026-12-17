import Foundation

// Wire types for the chief dashboard's `GET /api/state` object (also each SSE
// event). Only the fields AgentBar reads are declared; everything else is
// ignored, and every field is optional so a schema drift degrades one value
// instead of failing the whole payload.

struct DashboardPayload: Decodable {
    let serverTimeTs: Double?
    /// The entries of `feeds` that read as feeds. `feeds` is also where a multi-machine dashboard
    /// keeps `machines` / `machinesConfigError`: an entry that is not a feed costs only itself.
    let feeds: [String: DashboardFeed]
    /// Names present in `feeds` whose value could not be read as a feed (null, not an object).
    let unreadableFeedNames: Set<String>
    let agents: [DashboardAgent]
    let needsYou: [DashboardNeedsYou]
    let boardRows: [DashboardBoardRow]?
    /// Claude Desktop sessions with no running process (`computed.sleepingSessions`); empty from
    /// an older dashboard. See `SleepingSessionMapper`.
    let sleepingSessions: [DashboardSleepingSession]
    /// Who-reports-to-whom, when this dashboard computes it. Nil when the key is absent, null, or
    /// unreadable — all three read as "feature unavailable" (`AgentTreeMapper`, `AgentTreeModel`),
    /// never as an error: an older dashboard simply predates this field.
    let agentTree: AgentTreeWirePayload?
    /// The shared pinned agents, newest first (`session_pins.py`). Nil when absent: an older dashboard
    /// without pins, and the Pin feature hides (`StatusSnapshot.pins`).
    let pins: [AgentPin]?

    fileprivate enum CodingKeys: String, CodingKey { case serverTimeTs, feeds, computed, board, agentTree, pins }
    private enum ComputedKeys: String, CodingKey { case agents, needsYou, sleepingSessions }
    private enum BoardKeys: String, CodingKey { case rows }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: CodingKeys.self)
        serverTimeTs = root.lenient(.serverTimeTs)
        agentTree = root.lenient(.agentTree)
        pins = (root.lenient(.pins) as LenientArray<AgentPin>?)?.elements
        (feeds, unreadableFeedNames) = Self.readFeeds(root)
        if let computed = try? root.nestedContainer(keyedBy: ComputedKeys.self, forKey: .computed) {
            agents = (computed.lenient(.agents) as LenientArray<DashboardAgent>?)?.elements ?? []
            needsYou = (computed.lenient(.needsYou) as LenientArray<DashboardNeedsYou>?)?.elements ?? []
            sleepingSessions = (computed.lenient(.sleepingSessions) as LenientArray<DashboardSleepingSession>?)?.elements ?? []
        } else {
            agents = []
            needsYou = []
            sleepingSessions = []
        }
        if let board = try? root.nestedContainer(keyedBy: BoardKeys.self, forKey: .board) {
            boardRows = (board.lenient(.rows) as LenientArray<DashboardBoardRow>?)?.elements
        } else {
            boardRows = nil
        }
    }
}

extension DashboardPayload {
    /// Reads `feeds` entry by entry: one odd value (a null, a scalar) never costs the others.
    fileprivate static func readFeeds(_ root: KeyedDecodingContainer<CodingKeys>) -> ([String: DashboardFeed], Set<String>) {
        guard let container = try? root.nestedContainer(keyedBy: AnyCodingKey.self, forKey: .feeds) else { return ([:], []) }
        var feeds: [String: DashboardFeed] = [:]
        var unreadable: Set<String> = []
        for key in container.allKeys {
            if let feed = try? container.decode(DashboardFeed.self, forKey: key) {
                feeds[key.stringValue] = feed
            } else {
                unreadable.insert(key.stringValue)
            }
        }
        return (feeds, unreadable)
    }
}

/// A coding key for objects whose keys are data (feed names), not a fixed set.
struct AnyCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

struct DashboardFeed: Decodable {
    let refreshIntervalSec: Double?
    let warming: Bool?
    let ageSec: Double?
    let broken: Bool?
    let error: String?

    private enum CodingKeys: String, CodingKey { case refreshIntervalSec, warming, ageSec, broken, error }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        refreshIntervalSec = container.lenient(.refreshIntervalSec)
        warming = container.lenient(.warming)
        ageSec = container.lenient(.ageSec)
        broken = container.lenient(.broken)
        error = container.lenient(.error)
    }
}

/// A parsed AskUserQuestion picker (`classify_pane.parse_question_block`). Also
/// the shape of `next` in an answer reply. Strings are kept exactly as sent:
/// the dashboard compares `title` and `question` verbatim when answering.
struct DashboardQuestion: Decodable {
    let title: String?
    let question: String?
    let multi: Bool?
    let options: [DashboardQuestionOption]
    /// Claude's last prose above the picker: a fallback for "what was I asked".
    let context: String?

    private enum CodingKeys: String, CodingKey { case title, question, multi, options, context }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = container.lenient(.title)
        question = container.lenient(.question)
        multi = container.lenient(.multi)
        context = container.lenient(.context)
        options = (container.lenient(.options) as LenientArray<DashboardQuestionOption>?)?.elements ?? []
    }
}

struct DashboardQuestionOption: Decodable {
    /// The number the picker shows; what a digit key selects.
    let index: Int?
    let label: String?
    let desc: String?
    let checked: Bool?
    /// The free-text row.
    let other: Bool?

    private enum CodingKeys: String, CodingKey { case index, label, desc, checked, other }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = container.lenient(.index)
        label = container.lenient(.label)
        desc = container.lenient(.desc)
        checked = container.lenient(.checked)
        other = container.lenient(.other)
    }
}

struct DashboardAgent: Decodable {
    let paneId: String?
    /// herdr tab id ("w6:t2", no machine prefix); absent on status-only rows and older dashboards.
    let tabId: String?
    let label: String?
    let cwd: String?
    let hookState: String?
    let hookSinceSec: Double?
    /// Remote (Air) panes only: seconds since the pane's screen last changed (~15s sweep); null until a change is
    /// seen. An activity clock for ranking, not hook data — see `AgentSnapshot.activitySeconds`.
    let screenActivitySec: Double?
    let hasHookData: Bool?
    let residue: Bool?
    let agentSession: String?
    let hookReason: String?
    let screenState: String?
    let screenSignal: String?
    let screenQuestion: DashboardQuestion?
    let rowId: String?
    let actions: DashboardActions?
    /// "herdr" | "claude-desktop" | "claude-cli"; absent from an older dashboard (= herdr).
    let source: String?
    /// A Claude Desktop row: `claude://code/continue?session=…`.
    let openUrl: String?
    /// A Claude CLI row running in tmux: "session:@w.%p".
    let tmuxTarget: String?
    /// How a message reaches the row: "pane" | "inbox" (a status-only session's peer socket) | null.
    let messageVia: String?
    /// herdr's `agent` field: "claude" | "opencode" | "codex" | …; absent from an older dashboard.
    let agentKind: String?
    /// Why the dashboard would refuse a message to this row; null when it would not (absent = older dashboard).
    let messageRefusal: String?
    /// False when the agent can't Read an image attached from this Mac (it runs on another machine); absent = older dashboard.
    let acceptsImages: Bool?
    /// A status-only row's pending hook-bridge prompt (also on its `needsYou` entry).
    let hookRequest: DashboardHookRequest?
    /// A waiting status-only row's question read from its transcript (display only; never next to a `hookRequest`).
    let transcriptQuestion: DashboardTranscriptQuestion?
    /// An idle status-only row's end-of-turn question (Claude Desktop wrap_up); see `WrapUpQuestion`.
    let wrapUpQuestion: DashboardWrapUpQuestion?
    /// The pane's screen shows a Claude account wall (usage/session limit, no credit); see `account_rotation.py`.
    let limitWall: Bool?
    /// Which Claude account the session runs on: an `accounts.json` id, "default" (~/.claude), or null (unknown).
    let account: String?
    /// The dashboard's one needs-you rule (`needs_you_sections.py`): which section this row is in
    /// ("needsYou" | "olderQuestions" | "suggested" | "working" | "parked" | "finished"). Absent from an older dashboard.
    let section: String?
    /// Why it waits ("permission" | "question" | "turn-end-question" | "login" | "waiting"), null when it doesn't.
    let reason: String?
    /// Stable identity (`machine|project|label`) the server's park store and pins key on.
    let pinKey: String?
    /// The row's machine feed is down: this is its last known reading.
    let feedStale: Bool?
    /// The unsent text in the pane's input box (`classify_pane.parse_composer_draft`); null when none.
    let screenDraft: DashboardScreenDraft?
    /// How the row is answered: "draft" for a "typing" row (its unsent draft) or a "suggested" row (Claude's
    /// suggested next message). Absent from an older dashboard.
    let answerMode: String?
    /// Claude Code's after-turn suggested next message in the pane's empty input box (`{text, turnRunning}`);
    /// null when none. The row's answer when the dashboard files it under Suggested.
    let screenSuggestion: DashboardScreenDraft?

    private enum CodingKeys: String, CodingKey {
        case limitWall, account, section, reason, pinKey, feedStale, screenDraft, answerMode, screenSuggestion
        case paneId, tabId, label, cwd, hookState, hookSinceSec, screenActivitySec, hasHookData, residue
        case agentSession, hookReason, screenState, screenSignal, screenQuestion, rowId, actions
        case source, openUrl, tmuxTarget, messageVia, agentKind, messageRefusal, acceptsImages, hookRequest, transcriptQuestion
        case wrapUpQuestion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paneId = container.lenient(.paneId)
        tabId = container.lenient(.tabId)
        label = container.lenient(.label)
        cwd = container.lenient(.cwd)
        hookState = container.lenient(.hookState)
        hookSinceSec = container.lenient(.hookSinceSec)
        screenActivitySec = container.lenient(.screenActivitySec)
        hasHookData = container.lenient(.hasHookData)
        residue = container.lenient(.residue)
        agentSession = container.lenient(.agentSession)
        hookReason = container.lenient(.hookReason)
        screenState = container.lenient(.screenState)
        screenSignal = container.lenient(.screenSignal)
        screenQuestion = container.lenient(.screenQuestion)
        rowId = container.lenient(.rowId)
        actions = container.lenient(.actions)
        source = container.lenient(.source)
        openUrl = container.lenient(.openUrl)
        tmuxTarget = container.lenient(.tmuxTarget)
        messageVia = container.lenient(.messageVia)
        agentKind = container.lenient(.agentKind)
        messageRefusal = container.lenient(.messageRefusal)
        acceptsImages = container.lenient(.acceptsImages)
        hookRequest = container.lenient(.hookRequest)
        transcriptQuestion = container.lenient(.transcriptQuestion)
        wrapUpQuestion = container.lenient(.wrapUpQuestion)
        limitWall = container.lenient(.limitWall)
        account = container.lenient(.account)
        section = container.lenient(.section)
        reason = container.lenient(.reason)
        pinKey = container.lenient(.pinKey)
        feedStale = container.lenient(.feedStale)
        screenDraft = container.lenient(.screenDraft)
        answerMode = container.lenient(.answerMode)
        screenSuggestion = container.lenient(.screenSuggestion)
    }
}

struct DashboardNeedsYou: Decodable {
    /// "question" | "blocked" | "feed-broken" (the last has no pane).
    let kind: String?
    let paneId: String?
    let detail: String?
    let sinceSec: Double?
    /// Present on a "question" row once the screen sweep has parsed the picker;
    /// before that the row carries only a display preview (not decoded here).
    let question: DashboardQuestion?
    /// The hook's early look at a picker (title and question only here), before the sweep has parsed it.
    let questionPreview: DashboardQuestionPreview?
    /// On a "blocked" row: the plain permission box, once the dashboard has parsed it
    /// (always sent, null when it has not; absent from an older dashboard).
    let permission: DashboardPermission?
    /// A status-only (pane-less) row's Claude session id: how it is matched to its agent row.
    let agentSession: String?
    /// A status-only entry's prompt held by the dashboard's hook bridge (oldest pending one per session).
    let hookRequest: DashboardHookRequest?
    /// A status-only entry's question read from its transcript when no hook request holds it (display only).
    let transcriptQuestion: DashboardTranscriptQuestion?
    /// A status-only "blocked" entry whose turn ended on a question (Claude Desktop wrap_up); see `WrapUpQuestion`.
    let wrapUpQuestion: DashboardWrapUpQuestion?
    /// The server's place for this entry (`needs_you_sections.py`): 0 = first. Absent from an older dashboard.
    let order: Int?
    /// "needsYou" | "olderQuestions" | "parked".
    let section: String?
    /// True for a sleeping Claude Desktop session's question (it has no live agent row).
    let asleep: Bool?
    /// Why it waits (e.g. "typing"); any string — an unknown one never fails the entry.
    let reason: String?
    /// "draft" on a "typing" entry: answered by submitting or replacing `draft`.
    let answerMode: String?
    /// A "typing" entry's unsent draft.
    let draft: DashboardScreenDraft?
    /// The agent's last message, as the dashboard read it.
    let lastMessage: String?

    private enum CodingKeys: String, CodingKey {
        case kind, paneId, detail, sinceSec, question, questionPreview, permission, agentSession, hookRequest
        case transcriptQuestion, wrapUpQuestion, order, section, asleep
        case reason, answerMode, draft, lastMessage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = container.lenient(.kind)
        paneId = container.lenient(.paneId)
        detail = container.lenient(.detail)
        sinceSec = container.lenient(.sinceSec)
        question = container.lenient(.question)
        questionPreview = container.lenient(.questionPreview)
        permission = container.lenient(.permission)
        agentSession = container.lenient(.agentSession)
        hookRequest = container.lenient(.hookRequest)
        transcriptQuestion = container.lenient(.transcriptQuestion)
        wrapUpQuestion = container.lenient(.wrapUpQuestion)
        order = container.lenient(.order)
        section = container.lenient(.section)
        asleep = container.lenient(.asleep)
        reason = container.lenient(.reason)
        answerMode = container.lenient(.answerMode)
        draft = container.lenient(.draft)
        lastMessage = container.lenient(.lastMessage)
    }
}

/// `transcriptQuestion`: the pending AskUserQuestion of a waiting Claude Desktop / CLI session, read by the
/// dashboard from the session transcript. Shown only — it cannot be answered from AgentBar.
struct DashboardTranscriptQuestion: Decodable {
    let header: String?
    let question: String?

    private enum CodingKeys: String, CodingKey { case header, question }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        header = container.lenient(.header)
        question = container.lenient(.question)
    }
}

/// A parsed permission box (`classify_pane.parse_permission_block`). Also the shape of
/// `next` in a permission reply. Strings are kept exactly as sent: the dashboard compares
/// them verbatim when a decision comes back.
struct DashboardPermission: Decodable {
    let tool: String?
    let detail: String?
    let title: String?
    let options: [Option]
    let cursorIndex: Int?
    /// "plan" on a plan-approval box (Claude's plan mode); absent on a tool-permission box.
    let kind: String?
    /// A plan box: the plan file named in the box's footer, verbatim (`~` unexpanded); null when absent.
    let planPath: String?
    /// The subagent that raised the box (`sourceAgent`); absent for the main agent's.
    let sourceAgent: String?
    /// A PreToolUse hook's reason for asking (`hookReason`); absent when no hook asked.
    let hookReason: String?

    struct Option: Decodable {
        let index: Int?
        let label: String?

        private enum CodingKeys: String, CodingKey { case index, label }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            index = container.lenient(.index)
            label = container.lenient(.label)
        }
    }

    private enum CodingKeys: String, CodingKey { case tool, detail, title, options, cursorIndex, kind, planPath, sourceAgent, hookReason }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tool = container.lenient(.tool)
        detail = container.lenient(.detail)
        title = container.lenient(.title)
        cursorIndex = container.lenient(.cursorIndex)
        kind = container.lenient(.kind)
        planPath = container.lenient(.planPath)
        sourceAgent = container.lenient(.sourceAgent)
        hookReason = container.lenient(.hookReason)
        options = (container.lenient(.options) as LenientArray<Option>?)?.elements ?? []
    }

    /// The prompt this describes; nil unless it is whole (a tool, a detail, a title and two or more numbered options).
    /// A plan box (`kind == "plan"`) has no detail (null): it is whole with a tool, a title and its options.
    var prompt: PermissionPrompt? {
        let isPlan = kind == "plan"
        guard let tool, !tool.isEmpty, let title, !title.isEmpty, let detail = isPlan ? "" : detail else { return nil }
        let parsed = options.compactMap { option -> PermissionPrompt.Option? in
            guard let index = option.index, let label = option.label else { return nil }
            return PermissionPrompt.Option(index: index, label: label)
        }
        guard parsed.count == options.count, parsed.count >= 2 else { return nil }
        return PermissionPrompt(
            tool: tool, detail: detail, title: title, options: parsed, cursorIndex: cursorIndex,
            kind: isPlan ? .plan : .tool, planPath: isPlan ? planPath : nil,
            sourceAgent: isPlan ? nil : sourceAgent, hookReason: isPlan ? nil : hookReason
        )
    }
}

/// A "question" row's display-only preview: which question, no options yet.
struct DashboardQuestionPreview: Decodable {
    let title: String?
    let question: String?

    private enum CodingKeys: String, CodingKey { case title, question }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = container.lenient(.title)
        question = container.lenient(.question)
    }

    var identity: QuestionIdentity? {
        guard let title, let question else { return nil }
        return QuestionIdentity(title: title, question: question)
    }
}

struct DashboardBoardRow: Decodable {
    let rowId: String?
    /// "live" | "ended"
    let status: String?
    let archived: Bool?
    let endedTs: Double?
    let endedNote: String?
    let label: String?
    let paneId: String?
    /// `values["derived:push"]`: "" or e.g. "3 ahead — not pushed".
    let pushText: String?
    let cwd: String?
    /// Server-resolved stop/close availability. On an ended row, `close` is
    /// enabled while the pane still exists (the agent was stopped, the pane was not).
    let actions: DashboardActions?

    private enum CodingKeys: String, CodingKey {
        case rowId, status, archived, endedTs, endedNote, derived, values, actions
    }
    private enum DerivedKeys: String, CodingKey { case label, paneId }
    private enum ValueKeys: String, CodingKey {
        case push = "derived:push"
        case cwd = "derived:cwd"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rowId = container.lenient(.rowId)
        status = container.lenient(.status)
        archived = container.lenient(.archived)
        endedTs = container.lenient(.endedTs)
        endedNote = container.lenient(.endedNote)
        actions = container.lenient(.actions)
        if let derived = try? container.nestedContainer(keyedBy: DerivedKeys.self, forKey: .derived) {
            label = derived.lenient(.label)
            paneId = derived.lenient(.paneId)
        } else {
            label = nil
            paneId = nil
        }
        if let values = try? container.nestedContainer(keyedBy: ValueKeys.self, forKey: .values) {
            pushText = values.lenient(.push)
            cwd = values.lenient(.cwd)
        } else {
            pushText = nil
            cwd = nil
        }
    }
}

/// `POST /api/pins` reply: `{ok, pins, max}`, or `{ok: false, error, pins?}` (a 409 limit refusal carries the list).
struct DashboardPinsResponse: Decodable {
    let ok: Bool?
    let error: String?
    let pins: LenientArray<AgentPin>?
}
