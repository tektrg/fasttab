/**
 * A row that waits on the owner never opens on a detail without the question.
 *
 * Live bug (Pro, 2026-12-12): rows in Needs you opened on a detail that showed
 * only the last message (Desktop hook prompts: the transcript form needs a
 * pane), or nothing at all (asleep Desktop wrap-up questions: ended row), or
 * no picker (a pane picker the transcript did not carry). The detail now reads
 * the server's needs-you entry for the row (`ask`, needs_you_sections.entry_ask).
 *
 * Fixture `fixtures/needs-you-asks.json` is the Python test's file, byte-identical
 * (dashboard/tests/test_needs_you_ask.py fails on drift): real entry shapes.
 */
import { afterEach, describe, expect, test } from "bun:test";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { MantineProvider } from "@mantine/core";
import { RowDetailExtras } from "../components/RowDetailExtras";
import { PromptSheet } from "../components/phone/PromptSheet";
import { NeedsYouProvider } from "../NeedsYouContext";
import { theme } from "../theme";
import type { BoardRow, NeedsYouAsk, NeedsYouRow } from "../types";
import cases from "./fixtures/needs-you-asks.json";

type Case = { name: string; entry: NeedsYouRow; ask: NeedsYouAsk };
const all = cases as unknown as Case[];

const realFetch = globalThis.fetch;
afterEach(() => {
  globalThis.fetch = realFetch;
  document.body.innerHTML = "";
});

/** /api/session/latest: a live transcript with a last message and NO pending form
 *  (the live shape for the pane picker), or "not live" (asleep / ended rows). */
function stubLatest(live: boolean) {
  globalThis.fetch = (async () => ({
    json: async () =>
      live
        ? { ok: true, rowId: "r", latestMessage: "LAST MESSAGE TEXT", pendingQuestion: null }
        : { ok: false, error: "row r is not live" },
  })) as unknown as typeof fetch;
}

function entryOf(c: Case, rowId: string): NeedsYouRow {
  return { ...c.entry, rowId, ask: c.ask, reason: "question", answerMode: c.ask.answerMode };
}

function boardRow(entry: NeedsYouRow, status: "live" | "ended"): BoardRow {
  return {
    rowKind: "session",
    rowId: entry.rowId!,
    status,
    derived: {
      paneId: entry.paneId,
      paneIdSanitized: entry.paneId,
      label: entry.label,
      cwd: null,
      focused: false,
      hookState: "blocked",
      hookSinceSec: 1,
      herdrStatus: "idle",
      disagree: false,
      hasHookData: true,
      screenState: entry.paneId ? "NEEDS_HUMAN" : null,
      source: entry.source,
    } as BoardRow["derived"],
    values: {},
  };
}

function mount(node: React.ReactNode, needsYou: NeedsYouRow[]) {
  const host = document.createElement("div");
  document.body.appendChild(host);
  const root = createRoot(host);
  act(() => {
    root.render(
      <MantineProvider theme={theme}>
        <NeedsYouProvider entries={needsYou}>{node}</NeedsYouProvider>
      </MantineProvider>,
    );
  });
  return host;
}

async function settle() {
  await act(async () => {
    for (let i = 0; i < 4; i++) await Promise.resolve();
  });
}

const askable = all.filter((c) => c.ask.kind !== "feed-broken");

describe("row detail renders the server's ask for every kind", () => {
  for (const c of askable) {
    test(c.name, async () => {
      // Pane-less Desktop wrap-up rows are asleep/ended on the board; the rest are live.
      const ended = c.ask.kind === "wrap-up";
      stubLatest(!ended);
      const entry = entryOf(c, "row-" + c.name.length);
      const host = mount(<RowDetailExtras row={boardRow(entry, ended ? "ended" : "live")} onToast={() => {}} />, [entry]);
      await settle();
      const text = host.textContent ?? "";
      // The question / prompt text itself, never only the last message.
      expect(text).toContain(c.ask.text.slice(0, 40));
      // Every option the server listed is visible.
      for (const o of c.ask.options) expect(text).toContain(o.label);
    });
  }

  test("a live pane picker the transcript does not carry is answerable (Confirm & Send)", async () => {
    stubLatest(true);
    const c = all.find((x) => x.ask.kind === "picker")!;
    const entry = entryOf(c, "pick");
    const host = mount(<RowDetailExtras row={boardRow(entry, "live")} onToast={() => {}} />, [entry]);
    await settle();
    expect(host.textContent).toContain("LAST MESSAGE TEXT");
    expect(host.textContent).toContain("Confirm");
  });

  test("a row with no structured options shows the question, the reason and where to answer", async () => {
    stubLatest(true);
    const c = all.find((x) => x.name.startsWith("desktop waiting, nothing readable"))!;
    const entry = entryOf(c, "plain");
    const host = mount(<RowDetailExtras row={boardRow(entry, "live")} onToast={() => {}} />, [entry]);
    await settle();
    const text = host.textContent ?? "";
    expect(text).toContain("Claude is waiting for your input");
    expect(text).toContain("Answer it in Claude on the Mac");
  });

  test("a row with no needs-you entry keeps the old detail (last message only)", async () => {
    stubLatest(true);
    const c = all.find((x) => x.ask.kind === "picker")!;
    const entry = entryOf(c, "nobody");
    const host = mount(<RowDetailExtras row={boardRow(entry, "live")} onToast={() => {}} />, []);
    await settle();
    expect(host.textContent).toContain("LAST MESSAGE TEXT");
    expect(host.textContent).not.toContain(c.ask.text);
  });
});

describe("phone prompt sheet is never empty", () => {
  for (const c of askable.filter((x) => !x.entry.paneId)) {
    test(c.name, async () => {
      stubLatest(false);
      const entry = entryOf(c, "sheet-" + c.name.length);
      mount(<PromptSheet row={entry} onClose={() => {}} onToast={() => {}} />, [entry]);
      await settle();
      const text = document.body.textContent ?? "";
      expect(text).toContain(c.ask.text.slice(0, 40));
    });
  }
});

describe("wiring", () => {
  test("both the desktop and the phone tree provide the needs-you entries to row details", async () => {
    const src = await Bun.file(new URL("../App.tsx", import.meta.url)).text();
    expect(src.match(/<NeedsYouProvider entries=\{state\.computed\.needsYou\}>/g)?.length).toBe(2);
  });
});
