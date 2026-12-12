/**
 * Needs you › "typing": a Claude Code pane whose input box holds typed but
 * unsent text. The row shows a Typing chip; its detail shows the last message
 * and the draft in an editable box, with Submit draft / Replace & send
 * (POST /api/session/draft).
 *
 * Fixture `fixtures/needs-you-draft.json` is the server test's file,
 * byte-identical (dashboard/tests/fixtures/needs-you-draft.json): the real
 * agent row, needs-you entry and request bodies.
 */
import { afterEach, describe, expect, test } from "bun:test";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { MantineProvider } from "@mantine/core";
import { RowDetailExtras } from "../components/RowDetailExtras";
import { NeedsYou } from "../components/NeedsYou";
import { needsYouChips } from "../components/phone/phoneModel";
import { NeedsYouProvider } from "../NeedsYouContext";
import { theme } from "../theme";
import type { BoardRow, NeedsYouRow } from "../types";
import fixture from "./fixtures/needs-you-draft.json";

const entry = fixture.needsYou[0] as unknown as NeedsYouRow;
const agent = fixture.agents[0];

const realFetch = globalThis.fetch;
afterEach(() => {
  globalThis.fetch = realFetch;
  document.body.innerHTML = "";
});

type Call = { url: string; body: unknown };

/** /api/session/latest answers with the fixture's last message; /api/session/draft
 *  with `draftReply` (a promise to hold a request in flight). */
function stubFetch(draftReply: () => Promise<unknown>): Call[] {
  const calls: Call[] = [];
  globalThis.fetch = (async (url: string, init?: RequestInit) => {
    const body = init?.body ? JSON.parse(String(init.body)) : undefined;
    calls.push({ url, body });
    if (url.startsWith("/api/session/draft")) {
      const reply = await draftReply();
      return { status: 200, ok: true, json: async () => reply };
    }
    return {
      status: 200,
      ok: true,
      json: async () => ({ ok: true, rowId: agent.rowId, latestMessage: entry.lastMessage, pendingQuestion: null }),
    };
  }) as unknown as typeof fetch;
  return calls;
}

function boardRow(): BoardRow {
  return {
    rowKind: "session",
    rowId: agent.rowId,
    status: "live",
    derived: { ...agent, paneIdSanitized: agent.paneId, focused: false, herdrStatus: "idle", disagree: false, hasHookData: true } as unknown as BoardRow["derived"],
    values: {},
  };
}

function mount(node: React.ReactNode) {
  const host = document.createElement("div");
  document.body.appendChild(host);
  const root = createRoot(host);
  act(() => {
    root.render(
      <MantineProvider theme={theme}>
        <NeedsYouProvider entries={[entry]}>{node}</NeedsYouProvider>
      </MantineProvider>,
    );
  });
  return host;
}

async function settle() {
  await act(async () => {
    for (let i = 0; i < 6; i++) await Promise.resolve();
  });
}

function button(host: HTMLElement, label: string): HTMLButtonElement {
  const b = [...host.querySelectorAll("button")].find((x) => x.textContent?.trim() === label);
  if (!b) throw new Error("no button " + label);
  return b as HTMLButtonElement;
}

function setTextarea(el: HTMLTextAreaElement, value: string) {
  const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), "value")!.set!;
  act(() => {
    setter.call(el, value);
    el.dispatchEvent(new Event("input", { bubbles: true }));
  });
}

async function openDetail() {
  const host = mount(<RowDetailExtras row={boardRow()} onToast={() => {}} />);
  await settle();
  return host;
}

describe("Typing chip on the row", () => {
  test("phone row chips say Typing", () => {
    expect(needsYouChips(entry)).toContain("Typing");
  });

  test("desktop Needs you list shows a Typing chip with the keyboard icon", () => {
    stubFetch(async () => ({}));
    const host = mount(<NeedsYou rows={[entry]} onFocus={() => {}} onToast={() => {}} />);
    const chip = host.querySelector(".draft-typing-chip");
    expect(chip?.textContent).toContain("Typing");
    expect(chip?.querySelector("svg.lucide-keyboard")).not.toBeNull();
  });
});

describe("typing row detail", () => {
  test("shows the last message and the draft prefilled, newlines kept", async () => {
    stubFetch(async () => ({}));
    const host = await openDetail();
    expect(host.textContent).toContain("Done. What next?");
    const ta = host.querySelector("textarea") as HTMLTextAreaElement;
    expect(ta.value).toBe(entry.draft!.text);
    expect(ta.value.split("\n").length).toBe(3);
  });

  test("Submit draft posts the exact submit body", async () => {
    const calls = stubFetch(async () => ({ ok: true, state: "sent", reason: "submitted" }));
    const host = await openDetail();
    act(() => button(host, "Submit draft").click());
    await settle();
    const posts = calls.filter((c) => c.url === fixture.action.path);
    expect(posts.length).toBe(1);
    expect(posts[0].body).toEqual(fixture.action.submit);
    expect(host.textContent).toContain("Sent");
  });

  test("Replace & send posts mode replace with the edited text", async () => {
    const calls = stubFetch(async () => ({ ok: true, state: "sent", reason: "replaced" }));
    const host = await openDetail();
    setTextarea(host.querySelector("textarea") as HTMLTextAreaElement, fixture.action.replace.text);
    act(() => button(host, "Replace & send").click());
    await settle();
    const posts = calls.filter((c) => c.url === fixture.action.path);
    expect(posts.length).toBe(1);
    expect(posts[0].body).toEqual(fixture.action.replace);
  });

  test("Replace & send is disabled while the box is empty", async () => {
    stubFetch(async () => ({}));
    const host = await openDetail();
    setTextarea(host.querySelector("textarea") as HTMLTextAreaElement, "   ");
    expect(button(host, "Replace & send").disabled).toBe(true);
  });

  test("both buttons are disabled while a request is in flight, one request only", async () => {
    let release: (v: unknown) => void = () => {};
    const calls = stubFetch(() => new Promise((r) => (release = r)));
    const host = await openDetail();
    act(() => button(host, "Submit draft").click());
    await settle();
    expect(button(host, "Submit draft").disabled).toBe(true);
    expect(button(host, "Replace & send").disabled).toBe(true);
    act(() => button(host, "Submit draft").click());
    await settle();
    expect(calls.filter((c) => c.url === fixture.action.path).length).toBe(1);
    release({ ok: true, state: "sent", reason: "submitted" });
    await settle();
    expect(button(host, "Replace & send").disabled).toBe(false);
  });

  test("a draft-changed refusal shows the error and says the draft changed", async () => {
    stubFetch(async () => ({ ok: false, error: "the draft in the pane changed", code: "draft-changed" }));
    const host = await openDetail();
    act(() => button(host, "Submit draft").click());
    await settle();
    expect(host.textContent).toContain("the draft in the pane changed");
    expect(host.textContent).toContain("changed in the terminal");
  });

  test("other refusals show the server's error", async () => {
    stubFetch(async () => ({ ok: false, error: "Claude is working", code: "working" }));
    const host = await openDetail();
    act(() => button(host, "Submit draft").click());
    await settle();
    expect(host.textContent).toContain("Claude is working");
  });

  test("collapsed paste and truncation notes", async () => {
    stubFetch(async () => ({}));
    const e2 = { ...entry, draft: { ...entry.draft!, collapsed: true, truncated: true } };
    const host = document.createElement("div");
    document.body.appendChild(host);
    act(() => {
      createRoot(host).render(
        <MantineProvider theme={theme}>
          <NeedsYouProvider entries={[e2]}>
            <RowDetailExtras row={boardRow()} onToast={() => {}} />
          </NeedsYouProvider>
        </MantineProvider>,
      );
    });
    await settle();
    expect(host.textContent).toContain("collapsed paste");
    expect(host.textContent).toContain("4000");
  });
});
