/** The shared needs-you contract (.claude/needs-you-contract.md): the server's
 *  payload for one fixture state must render into exactly the expected
 *  sections here, in Python (dashboard/tests/test_needs_you_sections.py) and
 *  in Swift (AgentBarTests NeedsYouContractTests). The fixture is a byte copy of
 *  dashboard/tests/fixtures/needs-you-contract.json (the Python test fails on drift). */
import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { AgentRow, BoardRow, NeedsYouRow, SleepingSession } from "../types";
import { agentSections, buildAgents, groupInbox, inboxBadgeCount } from "../components/phone/phoneModel";
import { notRunningText, pinnedEntries } from "../pins";
import type { Pin } from "../types";

const fx = JSON.parse(readFileSync(join(import.meta.dir, "fixtures", "needs-you-contract.json"), "utf8"));
const computed = fx.statePayload.computed as { agents: AgentRow[]; needsYou: NeedsYouRow[]; sleepingSessions: SleepingSession[] };
const want = fx.sections as Record<string, string[]>;

/** The live board rows the server builds from these agents (_annotate_live_rows copies `section`). */
function boardRow(a: AgentRow & { rowId: string; section: string }): BoardRow {
  return {
    rowKind: "session",
    rowId: a.rowId,
    status: "live",
    section: a.section as BoardRow["section"],
    reason: (a as { reason?: string | null }).reason ?? null,
    pinKey: (a as { pinKey?: string }).pinKey,
    derived: {
      paneId: a.paneId,
      paneIdSanitized: null,
      label: a.label,
      cwd: a.cwd ?? null,
      focused: false,
      hookState: a.hookState,
      hookSinceSec: a.hookSinceSec,
      herdrStatus: null,
      disagree: false,
      hasHookData: !!a.hasHookData,
      screenState: a.screenState ?? null,
      machine: a.machine,
    },
    values: {},
  } as BoardRow;
}

describe("needs-you contract (shared fixture)", () => {
  const inbox = groupInbox(computed.needsYou);
  const agents = buildAgents(
    computed.agents.map((a) => boardRow(a as never)),
    { excludeInbox: true },
    computed.sleepingSessions,
    fx.now,
  );
  const byBucket = Object.fromEntries(agentSections(agents, "all").map((s) => [s.bucket, s.rows.map((r) => r.name)]));

  test("Needs you: feed notices + waiting rows, in the server's order", () => {
    expect([...inbox.feed, ...inbox.needsYou].map((n) => n.label)).toEqual(want.needsYou);
  });

  test("Older questions: the collapsed group, in the server's order", () => {
    expect(inbox.older.map((n) => n.label)).toEqual(want.olderQuestions);
  });

  test("Suggested: its own group, in the server's order", () => {
    expect(inbox.suggested.map((n) => n.label)).toEqual(want.suggested);
  });

  test("parked entries never reach the Inbox", () => {
    const shown = [...inbox.feed, ...inbox.needsYou, ...inbox.older].map((n) => n.label);
    for (const label of want.parked) expect(shown).not.toContain(label);
  });

  test("Agents tab: Working / Finished / Parked / Sleeping as the server filed them", () => {
    expect(byBucket.working ?? []).toEqual(want.working);
    expect(byBucket.finished ?? []).toEqual(want.finished);
    expect(byBucket.parked ?? []).toEqual(want.parked);
    expect(byBucket.sleeping ?? []).toEqual(want.sleeping);
  });

  test("no row is listed twice across Inbox and Agents", () => {
    const all = [...inbox.feed, ...inbox.needsYou, ...inbox.older, ...inbox.suggested].map((n) => n.label).concat(agents.map((a) => a.name));
    expect(new Set(all).size).toBe(all.length);
  });

  test("badge counts only Needs you (not older, parked or feed notices)", () => {
    expect(inboxBadgeCount(computed.needsYou)).toBe(want.needsYou.length - inbox.feed.length);
  });

  test("Pinned: pins match rows by pinKey, newest first; gone = Not running (also asserted in Swift)", () => {
    const all = buildAgents(computed.agents.map((a) => boardRow(a as never)), { excludeInbox: false }, computed.sleepingSessions, fx.now);
    const entries = pinnedEntries(fx.statePayload.pins as Pin[], all, computed.needsYou);
    const want = fx.pinned as { key: string; label: string | null; notRunning?: string }[];
    expect(entries.map((e) => [e.pin.key, e.agent?.name ?? null])).toEqual(want.map((p) => [p.key, p.label]));
    for (const e of entries) if (!e.agent) expect(notRunningText(e.pin)).toBe(want.find((p) => p.key === e.pin.key)?.notRunning ?? "");
  });
});
