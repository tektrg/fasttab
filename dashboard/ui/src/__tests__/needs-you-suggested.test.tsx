/**
 * Needs you › "suggested": Claude's after-turn suggested next message, drawn
 * dim in an idle pane's empty input box. Its own group ("Suggested (N)") below
 * the real asks, never in the Needs you count or badge. The row shows a
 * Suggested chip; its detail shows the suggestion in the editable box, marked
 * "Suggested by Claude", with Send suggestion / Edit & send
 * (POST /api/session/draft {suggested: true}).
 *
 * Fixture `fixtures/needs-you-suggested.json` is the server test's file,
 * byte-identical (dashboard/tests/fixtures/needs-you-suggested.json).
 */
import { afterEach, describe, expect, test } from "bun:test";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { MantineProvider } from "@mantine/core";
import { RowDetailExtras } from "../components/RowDetailExtras";
import { NeedsYou } from "../components/NeedsYou";
import { InboxTab } from "../components/phone/InboxTab";
import { groupInbox, inboxBadgeCount, needsYouChips } from "../components/phone/phoneModel";
import { NeedsYouProvider } from "../NeedsYouContext";
import { theme } from "../theme";
import type { BoardRow, NeedsYouRow } from "../types";
import fixture from "./fixtures/needs-you-suggested.json";
import typingFixture from "./fixtures/needs-you-draft.json";

const entry = fixture.needsYou[0] as unknown as NeedsYouRow;
const agent = fixture.agents[0];
const typing = typingFixture.needsYou[0] as unknown as NeedsYouRow;

const realFetch = globalThis.fetch;
afterEach(() => {
  globalThis.fetch = realFetch;
  document.body.innerHTML = "";
});

type Call = { url: string; body: unknown };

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

function mount(node: React.ReactNode, entries: NeedsYouRow[] = [entry]) {
  const host = document.createElement("div");
  document.body.appendChild(host);
  act(() => {
    createRoot(host).render(
      <MantineProvider theme={theme}>
        <NeedsYouProvider entries={entries}>{node}</NeedsYouProvider>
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

describe("grouping", () => {
  test("the server files it in its own section, not Needs you", () => {
    expect(entry.section).toBe("suggested");
    expect(fixture.sectionCounts.needsYou).toBe(0);
    expect(fixture.sectionCounts.suggested).toBe(1);
  });

  test("groupInbox puts it in Suggested; the badge does not count it", () => {
    const g = groupInbox([typing, entry]);
    expect(g.suggested.map((n) => n.label)).toEqual([entry.label]);
    expect(g.needsYou.map((n) => n.label)).toEqual([typing.label]);
    expect(inboxBadgeCount([typing, entry])).toBe(1);
  });

  test("phone Inbox: a Suggested (N) group after Needs you", () => {
    const host = mount(
      <InboxTab needsYou={[entry, typing]} workingCount={0} onOpen={() => {}} onGoAgents={() => {}} onToast={() => {}} />,
      [entry, typing],
    );
    const ids = [...host.querySelectorAll("section[data-section]")].map((s) => s.getAttribute("data-section"));
    expect(ids).toEqual(["needsYou", "suggested"]);
    const head = host.querySelector('section[data-section="suggested"] .phone-section-head');
    expect(head?.textContent).toContain("Suggested");
    expect(head?.textContent).toContain("1");
  });
});

describe("Suggested chip on the row", () => {
  test("phone row chips say Suggested", () => {
    expect(needsYouChips(entry)).toContain("Suggested");
  });

  test("desktop list shows a Suggested chip with the sparkles icon, not Typing", () => {
    stubFetch(async () => ({}));
    const host = mount(<NeedsYou rows={[entry]} onFocus={() => {}} onToast={() => {}} />);
    const chip = host.querySelector(".draft-suggested-chip");
    expect(chip?.textContent).toContain("Suggested");
    expect(chip?.querySelector("svg.lucide-sparkles")).not.toBeNull();
    expect(host.querySelector(".draft-typing-chip")).toBeNull();
  });
});

describe("suggested row detail", () => {
  test("shows the last message and the suggestion prefilled, marked Suggested by Claude", async () => {
    stubFetch(async () => ({}));
    const host = await openDetail();
    expect(host.textContent).toContain("Created both files. Nothing was run.");
    expect(host.textContent).toContain("Suggested by Claude");
    expect((host.querySelector("textarea") as HTMLTextAreaElement).value).toBe("run the test");
  });

  test("Send suggestion posts the exact submit body (suggested: true)", async () => {
    const calls = stubFetch(async () => ({ ok: true, state: "sent", reason: "sent" }));
    const host = await openDetail();
    act(() => button(host, "Send suggestion").click());
    await settle();
    const posts = calls.filter((c) => c.url === fixture.action.path);
    expect(posts.length).toBe(1);
    expect(posts[0].body).toEqual(fixture.action.submit);
    expect(host.textContent).toContain("Sent");
  });

  test("Edit & send posts mode replace with the edited text", async () => {
    const calls = stubFetch(async () => ({ ok: true, state: "sent", reason: "sent" }));
    const host = await openDetail();
    setTextarea(host.querySelector("textarea") as HTMLTextAreaElement, fixture.action.replace.text);
    act(() => button(host, "Edit & send").click());
    await settle();
    const posts = calls.filter((c) => c.url === fixture.action.path);
    expect(posts.length).toBe(1);
    expect(posts[0].body).toEqual(fixture.action.replace);
  });

  test("no typed-draft buttons on a suggestion", async () => {
    stubFetch(async () => ({}));
    const host = await openDetail();
    expect(() => button(host, "Submit draft")).toThrow();
    expect(() => button(host, "Replace & send")).toThrow();
  });

  test("single-flight: both buttons off while in flight, one request", async () => {
    let release: (v: unknown) => void = () => {};
    const calls = stubFetch(() => new Promise((r) => (release = r)));
    const host = await openDetail();
    act(() => button(host, "Send suggestion").click());
    await settle();
    expect(button(host, "Send suggestion").disabled).toBe(true);
    expect(button(host, "Edit & send").disabled).toBe(true);
    act(() => button(host, "Send suggestion").click());
    await settle();
    expect(calls.filter((c) => c.url === fixture.action.path).length).toBe(1);
    release({ ok: true, state: "sent" });
    await settle();
  });

  test("a suggestion-changed refusal says the suggestion changed", async () => {
    stubFetch(async () => ({ ok: false, error: "suggestion changed — Claude shows a different one now", code: "suggestion-changed" }));
    const host = await openDetail();
    act(() => button(host, "Send suggestion").click());
    await settle();
    expect(host.textContent).toContain("Claude shows a different one now");
    expect(host.textContent).toContain("updates on the next refresh");
  });
});
