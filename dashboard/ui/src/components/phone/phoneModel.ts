/** Pure logic behind the phone shell (tabs, Inbox, Agents) — no React/DOM, so
 *  counts, filters, grouping and empty-state copy are unit-tested directly. */
import type { BoardRow, NeedsYouRow, SleepingSession } from "../../types";
import { rowLabel } from "../../sessionActions";
import type { UiStatus } from "../../ui/status";
import { paneIdFit, type SearchableAgent } from "../../agentMatch";
import { folderBasename, type FolderGroupable } from "./folderGrouping";

export type PhoneTab = "inbox" | "agents" | "feedback" | "settings";

// ── Inbox ────────────────────────────────────────────────────────────────
// The server decides every entry's section and order (needs_you_sections.py,
// .claude/needs-you-contract.md); this side only splits and keeps the order.

/** Server order (`order`, 0 = first); payloads without it keep their own order. */
export function sortNeedsYou(rows: NeedsYouRow[]): NeedsYouRow[] {
  return rows
    .map((n, i) => ({ n, k: n.order ?? i }))
    .sort((a, b) => a.k - b.k)
    .map((x) => x.n);
}

/** Section of an entry; an older payload (no `section`) = Needs you. */
export function entrySection(n: NeedsYouRow): "needsYou" | "olderQuestions" | "parked" | "suggested" {
  return n.section ?? "needsYou";
}

export interface InboxGroups {
  /** Agents waiting on you now, most urgent first (server order). */
  needsYou: NeedsYouRow[];
  /** Waited past `olderAfterSec` (3 days): a collapsed group, still answerable. */
  older: NeedsYouRow[];
  /** Feed outage notices: shown, but not an agent waiting on you. */
  feed: NeedsYouRow[];
  /** Claude's suggested next messages on idle panes: an offer, its own group
   *  below the real asks, never in the badge. */
  suggested: NeedsYouRow[];
}

/** Parked entries are left out (they live in Agents › Parked). */
export function groupInbox(rows: NeedsYouRow[]): InboxGroups {
  const sorted = sortNeedsYou(rows);
  const agentRows = sorted.filter((n) => n.kind !== "feed-broken");
  return {
    needsYou: agentRows.filter((n) => entrySection(n) === "needsYou"),
    older: agentRows.filter((n) => entrySection(n) === "olderQuestions"),
    feed: sorted.filter((n) => n.kind === "feed-broken"),
    suggested: agentRows.filter((n) => entrySection(n) === "suggested"),
  };
}

/** Inbox tab badge: agents waiting on you now (not older, parked or feed notices). */
export function inboxBadgeCount(rows: NeedsYouRow[]): number {
  return groupInbox(rows).needsYou.length;
}

const REASON_WORD: Record<string, string> = {
  permission: "Permission",
  question: "Question",
  "turn-end-question": "Asks",
  login: "Log in",
  waiting: "Waiting",
  typing: "Typing",
  suggested: "Suggested",
};

/** One word saying why an entry waits (the reason chip), or null. */
export function reasonWord(n: NeedsYouRow): string | null {
  return (n.reason && REASON_WORD[n.reason]) ?? null;
}

/** Name-line chips on the phone row: machine (not this one), reason chip, asleep. */
export function needsYouChips(n: NeedsYouRow): string[] {
  return [n.machine && n.machine !== "local" ? n.machine : null, reasonWord(n), n.asleep ? "asleep" : null]
    .filter((x): x is string => !!x);
}

/** Desktop Pinned table detail: machine, reason chip, then the detail line. */
export function needsYouSubtitle(n: NeedsYouRow): string {
  const asleep = n.asleep ? "asleep" : null;
  return [n.machine && n.machine !== "local" ? n.machine : null, reasonWord(n), asleep, n.detail]
    .filter(Boolean)
    .join(" · ");
}

export function emptyInboxText(workingCount: number): string {
  if (workingCount <= 0) return "Nothing needs you.";
  return `Nothing needs you. ${workingCount} ${workingCount === 1 ? "agent" : "agents"} working.`;
}

export function needsYouUiStatus(kind: NeedsYouRow["kind"], reason?: NeedsYouRow["reason"]): UiStatus {
  if (reason === "question" || reason === "turn-end-question") return "ask";
  if (reason === "permission" || reason === "login" || reason === "waiting" || reason === "typing") return "need";
  if (reason === "suggested") return "done";
  return kind === "blocked" ? "need" : kind === "question" ? "ask" : "warn";
}

export function needsYouSearchable(n: NeedsYouRow): SearchableAgent {
  return { name: n.label, machine: n.machine || "local", status: n.detail, latestLine: n.detail, paneId: n.paneId };
}

export function initialsOf(name: string): string {
  const words = name.split(/[^A-Za-z0-9]+/).filter(Boolean);
  if (words.length >= 2) return (words[0][0] + words[1][0]).toUpperCase();
  return (words[0] ?? name).slice(0, 2).toUpperCase() || "?";
}

// ── Agents ───────────────────────────────────────────────────────────────

export type Bucket = "working" | "finished" | "parked" | "ended" | "sleeping";
export type AgentFilter = "all" | "working" | "finished" | "parked" | "sleeping" | "folder";

export interface PhoneAgent extends FolderGroupable {
  /** Board row behind it; null for a sleeping session the board doesn't list. */
  row: BoardRow | null;
  sleeping: SleepingSession | null;
  name: string;
  subtitle: string;
  ageSec: number | null;
  bucket: Bucket;
  ui: UiStatus;
  /** Server-issued pin identity (session_pins.py); null when the row has none. */
  pinKey: string | null;
}

const BUCKET_UI: Record<Bucket, UiStatus> = { working: "run", finished: "done", parked: "park", ended: "end", sleeping: "sleep" };

const IN_INBOX = new Set<string | undefined>(["needsYou", "olderQuestions", "suggested"]);

/** A live row's bucket, as the server filed it (`section`). An older payload
 *  (no section) keeps the old rule: archived = parked, else working. */
function liveBucket(r: BoardRow): Bucket {
  switch (r.section) {
    case "parked": return "parked";
    case "finished": return "finished";
    // An idle pane showing Claude's suggestion: its turn is done.
    case "suggested": return "finished";
    case "working": return "working";
    default: return r.archived ? "parked" : "working";
  }
}

function rowStatusText(row: BoardRow): string {
  const fromValues = row.values["derived:state"];
  if (typeof fromValues === "string" && fromValues) return fromValues;
  return row.derived.screenState || row.derived.hookState || "—";
}

export function agentSearchable(a: PhoneAgent): SearchableAgent {
  return {
    name: a.name,
    machine: a.machine,
    project: a.cwd,
    status: a.bucket,
    latestLine: a.subtitle,
    paneId: a.row?.derived.paneId ?? null,
    tabId: a.row?.derived.tabId ?? null,
  };
}

/** The pane id chip of a row the search found by its pane id ("w4:p6", "p6"),
 *  so the user sees why it is listed; null otherwise. A remote row already
 *  carries its machine chip, so the id drops the machine. */
export function matchedPaneChip(a: PhoneAgent, query: string): string | null {
  const paneId = a.row?.derived.paneId;
  if (!paneId || !query.trim() || !paneIdFit(agentSearchable(a), query)) return null;
  return paneId.startsWith(a.machine + ":") ? paneId.slice(a.machine.length + 1) : paneId;
}

export interface BuildAgentsOptions {
  /** Leave out rows the Inbox shows (server section needsYou / olderQuestions / suggested),
   *  so no row is listed twice. Off for the pinned rows, which carry their prompt. */
  excludeInbox: boolean;
}

/** Board rows + sleeping sessions -> the Agents tab's rows, bucketed by the
 *  server's `section`. An ended board row that is a sleeping Desktop session
 *  (same Claude session id) becomes ONE sleeping row that still opens the
 *  sheet (it can be woken by a message). */
export function buildAgents(
  rows: BoardRow[],
  opts: BuildAgentsOptions,
  sleeping: SleepingSession[],
  nowTs: number,
): PhoneAgent[] {
  const sleepingByRowId = new Map<string, SleepingSession>();
  for (const s of sleeping) if (s.cliSessionId) sleepingByRowId.set(s.cliSessionId, s);
  const inInbox = (section: string | undefined) => opts.excludeInbox && IN_INBOX.has(section);
  const used = new Set<string>();
  const out: PhoneAgent[] = [];

  for (const r of rows) {
    const ended = r.status === "ended";
    const asleep = ended ? sleepingByRowId.get(r.rowId) ?? null : null;
    if (asleep) used.add(r.rowId);
    if (inInbox(ended ? asleep?.section : r.section)) continue;
    const bucket: Bucket = asleep ? (asleep.section === "parked" ? "parked" : "sleeping") : ended ? "ended" : liveBucket(r);
    const line = String(r.values["derived:lastline"] ?? "").trim();
    const machine = r.derived.machine || "local";
    const text = ended ? r.endedNote || "ended" : line || rowStatusText(r);
    const stale = r.feedStale ? "last known" : null;
    out.push({
      row: r,
      sleeping: asleep,
      rowId: r.rowId,
      name: rowLabel(r),
      subtitle: [machine !== "local" ? machine : null, stale, text].filter(Boolean).join(" · "),
      ageSec: asleep ? Math.max(0, nowTs - asleep.lastActiveTs) : r.derived.hookSinceSec ?? null,
      cwd: r.derived.cwd ?? null,
      machine,
      needsYouKind: null,
      bucket,
      ui: BUCKET_UI[bucket],
      pinKey: r.pinKey ?? asleep?.pinKey ?? null,
    });
  }
  for (const s of sleeping) {
    if (s.cliSessionId && used.has(s.cliSessionId)) continue;
    if (inInbox(s.section)) continue;
    const bucket: Bucket = s.section === "parked" ? "parked" : "sleeping";
    out.push({
      row: null,
      sleeping: s,
      rowId: s.cliSessionId ?? s.desktopSessionId,
      name: s.label,
      subtitle: s.cwd ? `Desktop · ${folderBasename(s.cwd)}` : "Desktop",
      ageSec: Math.max(0, nowTs - s.lastActiveTs),
      cwd: s.cwd,
      machine: "local",
      needsYouKind: null,
      bucket,
      ui: BUCKET_UI[bucket],
      pinKey: s.pinKey ?? null,
    });
  }
  return out;
}

export interface FilterCounts {
  all: number;
  working: number;
  finished: number;
  parked: number;
  sleeping: number;
}

export function filterCounts(agents: PhoneAgent[]): FilterCounts {
  const n = (b: Bucket) => agents.filter((a) => a.bucket === b).length;
  return { all: agents.length, working: n("working"), finished: n("finished"), parked: n("parked"), sleeping: n("sleeping") };
}

export interface AgentSection {
  bucket: Bucket;
  title: string;
  rows: PhoneAgent[];
}

const SECTION_ORDER: [Bucket, string][] = [
  ["working", "Working"],
  ["finished", "Finished"],
  ["parked", "Parked"],
  ["ended", "Ended"],
  ["sleeping", "Sleeping"],
];

/** Status sections for a filter chip; empty sections are dropped. Folder mode
 *  is grouped elsewhere (`groupByFolder`), so it gets no sections here. */
export function agentSections(agents: PhoneAgent[], filter: AgentFilter): AgentSection[] {
  if (filter === "folder") return [];
  return SECTION_ORDER.filter(([b]) => filter === "all" || filter === b)
    .map(([bucket, title]) => ({ bucket, title, rows: agents.filter((a) => a.bucket === bucket) }))
    .filter((s) => s.rows.length > 0);
}

export function agentsEmptyText(filter: AgentFilter, searching: boolean): string {
  if (searching) return "No agents match.";
  switch (filter) {
    case "working": return "No agents working.";
    case "finished": return "Nothing finished.";
    case "parked": return "Nothing parked.";
    case "sleeping": return "No sleeping sessions.";
    default: return "No agents yet.";
  }
}

// ── Row sheet ────────────────────────────────────────────────────────────

/** Status badge for the sheet header, from the row alone (the sheet is also
 *  opened from the Agents tab, where no Needs-you entry is at hand). */
export function sheetStatus(row: BoardRow, asleep: boolean): UiStatus {
  if (row.status === "ended") return asleep ? "sleep" : "end";
  if (row.derived.screenPermission) return "need";
  if (row.derived.screenQuestion) return "ask";
  if (row.section === "parked" || (!row.section && row.archived)) return "park";
  return row.section === "finished" ? "done" : "run";
}

export type SheetTab = "activity" | "terminal" | "plan";

/** Tabs the sheet offers: Terminal needs a live pane, Plan only exists while
 *  a plan approval is pending. */
export function sheetTabs(row: BoardRow): SheetTab[] {
  const tabs: SheetTab[] = ["activity"];
  if (row.status !== "ended" && row.derived.paneId) tabs.push("terminal");
  if (hasPendingPlan(row)) tabs.push("plan");
  return tabs;
}

export function hasPendingPlan(row: BoardRow): boolean {
  return row.status !== "ended" && !!row.derived.paneId && row.derived.screenPermission?.kind === "plan";
}

/** A pending plan opens on its own tab: it is the thing waiting on you. */
export function defaultSheetTab(row: BoardRow): SheetTab {
  return hasPendingPlan(row) ? "plan" : "activity";
}

// ── Settings ─────────────────────────────────────────────────────────────

/** Names of the feeds currently broken (the dashboard's own health, not the
 *  phone's network). `machinesConfigError` and friends are not feeds. */
export function brokenFeeds(feeds: Record<string, unknown>): string[] {
  return Object.entries(feeds)
    .filter(([, f]) => !!f && typeof f === "object" && (f as { broken?: boolean }).broken === true)
    .map(([name]) => name);
}
