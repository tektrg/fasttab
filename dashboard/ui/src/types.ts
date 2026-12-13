// Mirror of GET /api/state from scripts/chief-dashboard-server.py.
// Computed fields come from the pure view module; board fields come from the
// local custom-column store.

export interface FeedSnapshot {
  name: string;
  refreshIntervalSec: number;
  lastSuccessTs: number | null;
  lastAttemptTs: number | null;
  lastDurationSec: number | null;
  ageSec: number | null;
  broken: boolean;
  warming: boolean;
  error: string | null;
  data: unknown;
}

export type FeedName =
  | "hookCache"
  | "herdr"
  | "paneScreen"
  | "paneTick"
  | "board";

export const FEED_ORDER: FeedName[] = [
  "hookCache",
  "herdr",
  "paneScreen",
  "paneTick",
  "board",
];

export interface QuestionOption {
  index: number;
  label: string;
  /** Screen-scraped indented line(s) under the option, or hook-tool-input
   *  description. May be absent on older payloads. */
  desc?: string;
  /** Hook-preview copy uses this name for the same text. */
  description?: string;
  checked: boolean;
  other: boolean;
}

export interface PickerQuestion {
  title: string;
  question: string;
  multi: boolean;
  options: QuestionOption[];
  cursorIndex: number | null;
  otherIndex: number | null;
  hasSubmit: boolean;
  /** Claude's last prose above the picker box, for answer context. */
  context?: string;
}

export interface QuestionPreview {
  title: string;
  question: string;
  multi: boolean;
  options: { index: number; label: string; description?: string }[];
}

// Mirrors server/lib/classify_pane.py's parse_permission_block /
// parse_plan_approval_block (row.permission on a NeedsYouRow, and
// row.derived.screenPermission on a BoardRow — same object, two field
// names) and Sources/AgentBar/Permission/PermissionPrompt.swift.
export interface PermissionOption {
  index: number;
  label: string;
}

export interface PermissionPrompt {
  /** "Bash", "Write", "Edit"... — always "ExitPlanMode" for a plan box. */
  tool: string;
  /** The command/file/args, or a multi-line "path\n+diff" for an edit box. Null for a plan box. */
  detail: string | null;
  title: string;
  options: PermissionOption[];
  cursorIndex: number | null;
  /** Additive: "plan" marks an ExitPlanMode approval box; absent/undefined = a plain tool box. */
  kind?: "plan";
  /** Plan box only: the plan file named in its footer, verbatim ("~" not expanded), or null. */
  planPath?: string | null;
}

// Mirrors server/lib/session_transcript.py's _build_form (GET
// /api/session/latest's pendingQuestion) and AgentBar's AskUserQuestionExtractor.
export interface PendingQuestionOption {
  label: string;
  description?: string;
}

export interface PendingQuestionEntry {
  header: string;
  question: string;
  isMultiSelect: boolean;
  options: PendingQuestionOption[];
}

export interface PendingQuestionForm {
  toolUseId: string;
  questions: PendingQuestionEntry[];
}

export interface SessionLatestResponse {
  ok: boolean;
  rowId?: string;
  machine?: string;
  latestMessage?: string | null;
  pendingQuestion?: PendingQuestionForm | null;
  error?: string;
}

export interface SessionPlanStatus {
  status: "noPath" | "unreadable" | "text";
  text?: string;
  truncated?: boolean;
  reason?: string;
}

export interface SessionPlanResponse {
  ok: boolean;
  rowId?: string;
  machine?: string;
  planPath?: string | null;
  plan?: SessionPlanStatus;
  error?: string;
}

/** A pane STOPPED, waiting for a keystroke — nothing else reaches this list.
 *  `blocked` = permission prompt · `question` = AskUserQuestion picker ·
 *  `feed-broken` = the list cannot see and says so. */
export type NeedsYouKind = "blocked" | "question" | "feed-broken" | "typing" | "suggested";

/** The one needs-you rule's verdict (server needs_you_sections.py, contract
 *  .claude/needs-you-contract.md). Clients render it, never re-decide. */
/** `suggested` (2026-12-13): Claude's suggested next message on an idle pane —
 *  an offer, its own group under Needs you, never in the needs-you count. */
export type ServerSection = "needsYou" | "olderQuestions" | "working" | "parked" | "finished" | "sleeping" | "suggested";
export type WaitReasonWord = "feed-broken" | "permission" | "question" | "turn-end-question" | "login" | "waiting" | "typing" | "suggested";
export type AnswerMode = "hook-card" | "pane" | "send-message" | "open-in-claude" | "open-app" | "terminal" | "draft";

/** Typed but unsent text in a Claude Code pane's input box (server screen read).
 *  `text` is cut to 4000 chars for display when `truncated`; `collapsed` = part
 *  of it is a "[Pasted text]" placeholder the screen cannot read. */
export interface ScreenDraft {
  text: string;
  rows: number;
  collapsed: boolean;
  truncated: boolean;
  turnRunning?: boolean;
  /** Claude's suggested next message (reason "suggested"), not the owner's
   *  typed text: sent with Send suggestion / Edit & send. */
  suggested?: boolean;
}

/** Server-decided fields carried on agents, sleeping sessions and live board rows. Absent on older payloads. */
export interface SectionFields {
  section?: ServerSection;
  reason?: WaitReasonWord | null;
  answerMode?: AnswerMode | null;
  /** The row's machine feed is down: this is its last known reading. */
  feedStale?: boolean;
}

/** Mirrors server/lib/transcript_wrap_up.py: app actions are already dropped,
 *  and `message` is always set (the label when the transcript had none). */
export interface WrapUpQuestion {
  ask: string;
  recap: string;
  actions: { label: string; message: string }[];
}

export interface NeedsYouRow {
  kind: NeedsYouKind;
  urgency: number;
  label: string;
  paneId: string | null;
  detail: string;
  sinceSec: number | null;
  identity: unknown;
  question?: PickerQuestion | null;
  // Phase 5: the hook's display-only copy of a just-opened picker (raw tool
  // input, never screen-parsed). Rendered as text with NO Confirm button —
  // the sweep's parsed `question` replaces it within one interval and stays
  // the only answerable one.
  questionPreview?: QuestionPreview | null;
  // A "blocked" row's parsed permission/plan box, or null when unparsable —
  // always present (never a missing key) on a "blocked" row.
  permission?: PermissionPrompt | null;
  // Pane-less rows only (Claude Desktop / a CLI outside herdr, `source`
  // "claude-desktop" | "claude-cli"): the session id, the prompt the
  // PermissionRequest hook holds (answerable here), or — with no hook
  // request — the question read from the transcript (display only).
  source?: string;
  agentSession?: string | null;
  hookRequest?: HookRequest | null;
  transcriptQuestion?: TranscriptQuestion | null;
  // Claude Desktop's end-of-turn question (wrap_up box) on an idle session:
  // answerable here by sending one action's message to the session inbox.
  wrapUpQuestion?: WrapUpQuestion | null;
  // "local" or a configured remote machine (e.g. "air-m1"). Absent on
  // older payloads — render as local.
  machine?: string;
  /** Server needs-you rule (needs_you_sections.py): where this entry is shown
   *  (`parked` = not in the Inbox), why it waits, how it is answered, and its
   *  place (0 = first). `asleep` = a sleeping Desktop session (answer wakes it). */
  section?: "needsYou" | "olderQuestions" | "parked" | "suggested";
  reason?: WaitReasonWord;
  answerMode?: AnswerMode | null;
  order?: number;
  rowId?: string | null;
  pinKey?: string | null;
  asleep?: boolean;
  /** What it waits on, always renderable (needs_you_sections.entry_ask).
   *  Absent on older servers. */
  ask?: NeedsYouAsk;
  /** reason "typing": the unsent draft in the pane's input box; reason
   *  "suggested": Claude's suggestion (`draft.suggested` true). */
  draft?: ScreenDraft | null;
  /** reason "suggested": the suggestion text. */
  suggestion?: string | null;
  /** The pane's last visible message (context for a draft). */
  lastMessage?: string | null;
}

export type NeedsYouAskKind =
  | "feed-broken" | "hook-question" | "hook-permission" | "picker" | "preview"
  | "permission" | "plan" | "wrap-up" | "transcript-question" | "login" | "waiting" | "draft" | "suggestion";

/** Server-built summary of a needs-you entry: `text` is never empty, `options`
 *  is [] when the prompt has none to show, `more` = questions queued behind it. */
export interface NeedsYouAsk {
  kind: NeedsYouAskKind;
  title: string;
  text: string;
  context: string;
  options: { label: string; description: string }[];
  multi: boolean;
  more: number;
  answerMode: AnswerMode | null;
}

// Mirrors server/lib/hook_permission_summary.py build_hook_request_view.
export interface HookQuestion {
  question: string;
  header: string;
  multiSelect: boolean;
  options: { label: string; description: string }[];
}

export interface HookRequest {
  requestId: string;
  /** Set for an OpenCode / Codex prompt (tui_answers.py); absent = Claude. */
  tool?: "opencode" | "codex";
  kind: "question" | "permission";
  toolName: string;
  sinceSec?: number;
  questions?: HookQuestion[];
  permission?: {
    title: string;
    detail: string;
    suggestions: { index: number; label: string }[];
  };
}

/** POST /api/hook/permission/<id>/answer body (hook_permission_summary.build_decision). */
export interface HookAnswer {
  behavior: "allow" | "deny";
  answers?: Record<string, string>;
  suggestionIndex?: number;
  message?: string;
}

// Mirrors server/lib/transcript_pending_question.py.
export interface TranscriptQuestion {
  header: string;
  question: string;
  questionCount: number;
}

export interface AgentRow extends SectionFields {
  rowId?: string;
  paneId: string | null;
  paneIdSanitized: string | null;
  tabId?: string | null;
  workspaceId?: string | null;
  label: string;
  cwd: string | null;
  focused: boolean;
  hookState: string | null;
  hookSinceSec: number | null;
  hookReason?: string | null;
  herdrStatus: string | null;
  disagree: boolean;
  hasHookData: boolean;
  // Parked on its own monitor/agent for longer than the 2h ceiling: the row
  // stops reading as working. Server-computed; absent on older payloads.
  backgroundWaitExpired?: boolean;
  residue?: boolean;
  agentSession?: string | null;
  // Phase 2 (remote herdr): "local" or a configured remote machine name
  // (e.g. "air-m1"). Absent on very old cached payloads — render as local.
  machine?: string;
  // Set only on the SECOND (and later) row sharing an agentSession UUID
  // across machines — names the session id it duplicates. Both rows are
  // kept and shown; this is a flag, never a merge (R6).
  duplicateOfSession?: string | null;
  screenState: string | null;
  screenSignal?: string | null;
  screenQuestion?: PickerQuestion | null;
  /** Typed but unsent text in the pane's input box (reason "typing"). */
  screenDraft?: ScreenDraft | null;
  /** Claude's dim suggested next message in the empty input box (reason "suggested"). */
  screenSuggestion?: { text: string; turnRunning?: boolean } | null;
  // The open plain yes/no permission box OR ExitPlanMode plan-approval box,
  // if any (parsed block, or null) — mutually exclusive with screenQuestion.
  screenPermission?: PermissionPrompt | null;
  // Phase 5/6: server-enriched on /api/state (and copied onto live board
  // rows). Optional — older payloads and stub agents omit them.
  memoryBytes?: number | null;
  actions?: Record<string, SessionActionState>;
  // Phase 8: % of the context window in use, parsed off the pane's status
  // line (null = unreadable, renders —). autocompactPct is the rare
  // "N% until auto-compact" countdown — a badge, not a column.
  contextPct?: number | null;
  autocompactPct?: number | null;
  // Where the row lives: "herdr" (a pane) or, for a pane-less status-only
  // row, "claude-desktop" | "claude-cli". Absent on older payloads.
  source?: string;
  // How a message reaches it: "pane" (typed into herdr) or "inbox" (the
  // session's own peer socket — arrives as a message from another agent, so
  // it can't approve permissions). null/absent = can't be messaged.
  messageVia?: "pane" | "inbox" | "wake" | null;
  // herdr's agent tool for a pane row ("claude", "opencode", "codex", …).
  agentKind?: string | null;
  // Where an OpenCode / Codex row's exact status comes from ("opencode-plugin",
  // "codex-hook", "codex-rollout"); absent for Claude and best-guess rows.
  statusSource?: string | null;
  // Set when the server refuses every message to this row (a non-Claude
  // pane whose prompts it can't see — server/lib/message_gate.py).
  messageRefusal?: string | null;
  // False when the agent runs on another machine: it can't Read an image
  // attached from this Mac (server/lib/image_attachments.py accepts_images).
  // Absent (older server) = true.
  acceptsImages?: boolean;
  // A prompt the PermissionRequest hook holds for this session, if any.
  hookRequest?: HookRequest | null;
  // Claude Desktop rows only: claude://code/continue?session=local_… (opens
  // that existing session in Claude.app on this Mac).
  openUrl?: string | null;
}

export type PropertyType =
  | "text"
  | "select"
  | "multi_select"
  | "number"
  | "checkbox"
  | "date";

export interface PropertyOption {
  id: string;
  name: string;
  color: string;
}

export interface BoardProperty {
  id: string;
  rowKind: string;
  name: string;
  type: PropertyType;
  options: PropertyOption[];
  source: "derived" | "stored";
  editable: boolean;
  position: number;
  width?: number | null;
}

export type BoardValue = string | number | boolean | string[] | null;

export interface BoardRow {
  rowKind: string;
  rowId: string;
  status?: "live" | "ended" | "active";
  endedTs?: number | null;
  derived: AgentRow;
  values: Record<string, BoardValue>;
  // Present on rows whose entity carries resolved links (work items).
  // Generic presence marker — renderers key off this, never off rowKind.
  links?: WorkItemLinks;
  // Phase 5/6: server-resolved ladder + archive entries, carried on live
  // rows (copied from the agents feed, never recomputed) and ended rows
  // (assessed from the pane feed). The UI renders them, never decides.
  actions?: Record<string, SessionActionState>;
  // Phase 6: board-only archive flag (hidden by default, never deleted).
  archived?: boolean;
  // Phase 8/9: carried top-level on live rows (see _annotate_live_rows —
  // the table reads /api/board, and Proof 2 checks these fields there).
  // Null = unreadable, renders —, never 0.
  contextPct?: number | null;
  autocompactPct?: number | null;
  // Lingering suffix, e.g. "ended · stopped by you".
  endedNote?: string;
  /** Stable identity for pinning (`machine|project|label`, server session_pins.py). */
  pinKey?: string;
  /** Live rows: the server needs-you rule's verdict (copied from the agent). */
  section?: ServerSection;
  reason?: WaitReasonWord | null;
  feedStale?: boolean;
}

export interface SessionActionState {
  enabled: boolean;
  needsConfirm: boolean;
  reason: string;
}

export interface WorkItemLinkTarget {
  id?: string;
  name?: string;
  label?: string;
  status?: string;
  source: "manual" | "authoritative" | "heuristic";
}

export interface WorkItemLinks {
  sessions: WorkItemLinkTarget[];
  branch: WorkItemLinkTarget | null;
  worktree: WorkItemLinkTarget | null;
}

export interface BoardState {
  rowKind: string;
  properties: BoardProperty[];
  rows: BoardRow[];
  view?: BoardView;
  groups?: BoardGroups;
  error?: string;
  feed?: {
    broken: boolean;
    warming: boolean;
    error: string | null;
    ageSec: number | null;
  };
}

export interface BoardGroup {
  key: string;
  rowIds: string[];
}

export interface BoardGroups {
  propertyId: string;
  editable: boolean;
  source: string;
  groups: BoardGroup[];
}

export type ViewLayout = "table" | "kanban";

export interface ViewColumn {
  propertyId: string;
  hidden: boolean;
  width?: number | null;
  /** Wrap long text onto multiple lines instead of one scrolling line. */
  wrap?: boolean | null;
  /** Pin the column to the left edge while scrolling sideways. */
  sticky?: boolean | null;
}

export interface ViewSort {
  propertyId: string;
  dir: "asc" | "desc";
}

export interface ViewFilter {
  propertyId: string;
  op: "is" | "is not" | "contains" | "is empty" | "is not empty" | ">" | "<";
  value?: unknown;
}

export interface BoardView {
  id: string;
  rowKind: string;
  name: string;
  layout: ViewLayout;
  columns: ViewColumn[];
  sort: ViewSort[];
  filters: ViewFilter[];
  groupBy: string | null;
  /** Kanban column sequence pins group keys; null = server order. */
  groupOrder?: string[] | null;
  position: number;
  createdTs: number;
  updatedTs: number;
}

/** One Desktop session with no running process (server/lib/desktop_sessions.py). */
export interface SleepingSession {
  desktopSessionId: string;
  /** The Claude session id — equals the ended board row's `rowId` when the
   *  board lists it (that row then carries `messageVia: "wake"`). */
  cliSessionId: string | null;
  label: string;
  cwd: string | null;
  lastActiveTs: number;
  openUrl: string;
  /** Stable identity for pinning (server session_pins.py). */
  pinKey?: string;
  rowId?: string | null;
  wrapUpQuestion?: WrapUpQuestion | null;
  section?: ServerSection;
  reason?: WaitReasonWord | null;
}

/** One pinned agent (GET/POST /api/pins, also on every state push). It
 *  outlives its session: no matching row = shown as not running. */
export interface Pin {
  key: string;
  /** Row label when pinned (display when the session is gone). */
  name: string;
  machine: string;
  /** Checkout folder name, lowercased. */
  project: string;
  pinnedAt: number;
}

export interface FullState {
  serverTimeTs: number;
  // Record<FeedName, ...> covers the named feeds; `machines` (per-machine
  // status summary, not a FeedSnapshot) and `machinesConfigError` (null when
  // there's no error — always present, so a broken dashboard-machines.json
  // is never indistinguishable from "no config file") ride alongside them.
  feeds: Record<FeedName, FeedSnapshot> & {
    machinesConfigError?: string | null;
  };
  computed: {
    needsYou: NeedsYouRow[];
    agents: AgentRow[];
    disagreementCount: number;
    residueCount: number;
    /** Claude Desktop sessions whose process stopped (server
     *  computed.sleepingSessions). Absent on older payloads. */
    sleepingSessions?: SleepingSession[];
    /** Rows per server section (needs_you_sections.py). Absent on older payloads. */
    sectionCounts?: Partial<Record<ServerSection, number>>;
    /** Machines whose feed is down (their rows are the last known reading). */
    staleMachines?: string[];
    olderAfterSec?: number;
  };
  board?: BoardState;
  /** Pinned agents, newest first. Absent on older payloads. */
  pins?: Pin[];
}

/** One entry in a row's reach history (GET /api/session/history). Covers
 *  both conversation (`message`) and the ladder verbs — the panel renders
 *  ladder entries as subordinate context, never as conversation. */
export type SessionHistoryAction =
  | "message"
  | "compact"
  | "stop"
  | "close"
  | "relaunch"
  | "archive"
  | "unarchive";

/** `queued` is a SUCCESS that lands when the worker's turn ends — never an
 *  invitation to re-send (that double-sends). `failed` never arrived. */
export type SessionHistoryStatus = "sent" | "queued" | "failed";

export interface SessionHistoryEntry {
  id: number;
  action: SessionHistoryAction;
  /** Unix seconds. */
  ts: number;
  actor: string;
  /** Null for ladder actions, which carry no body. */
  text: string | null;
  status: SessionHistoryStatus;
  reason?: string;
  /** The text is an 80-char stub recovered from before full text was
   *  stored — the UI must say so rather than pass a fragment off as the
   *  whole message. */
  truncated?: boolean;
}

export interface SessionHistoryResponse {
  ok: boolean;
  rowId?: string;
  entries?: SessionHistoryEntry[];
  error?: string;
}

/** GET /api/pane/screen — a SNAPSHOT, never a tail. The read costs ~2.5s
 *  server-side, so it is fired on demand only (open / Refresh). */
export interface PaneScreenResponse {
  ok: boolean;
  paneId?: string;
  lines?: string[];
  /** Unix seconds the pane was actually read. */
  readTs?: number;
  error?: string;
}

export type SelectChoice = { type: "select"; indices: number[] };
export type TextChoice = { type: "text"; value: string };
export type AnswerChoice = SelectChoice | TextChoice;
