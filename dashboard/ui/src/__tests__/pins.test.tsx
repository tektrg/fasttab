/**
 * Pinned agents: the pure model (optimistic writes, matching pins to sessions),
 * the phone home screen's Pinned section, the sheet menu's Pin item, and the
 * provider's optimistic write with rollback on a refused POST.
 */
import { afterEach, describe, expect, test } from "bun:test";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { MantineProvider } from "@mantine/core";
import { PhoneShell } from "../components/phone/PhoneShell";
import { PhoneSheet } from "../components/phone/PhoneSheet";
import { ToastProvider } from "../ui/Toast";
import { PinsProvider } from "../PinsContext";
import { theme } from "../theme";
import { applyPinAction, MAX_PINS, notRunningText, pinnedEntries } from "../pins";
import { buildAgents } from "../components/phone/phoneModel";
import { FEED_ORDER, type BoardRow, type FeedSnapshot, type FullState, type NeedsYouRow, type Pin } from "../types";

const realFetch = globalThis.fetch;
const unmounts: Array<() => void> = [];
afterEach(() => {
  for (const u of unmounts.splice(0)) {
    try {
      u();
    } catch {
      /* already unmounted */
    }
  }
  document.body.removeAttribute("style");
  window.localStorage.clear();
  globalThis.fetch = realFetch;
  document.body.innerHTML = "";
});

async function settle() {
  await act(async () => {
    for (let i = 0; i < 6; i++) await Promise.resolve();
  });
}

function mount(node: React.ReactNode) {
  const host = document.createElement("div");
  document.body.appendChild(host);
  const root = createRoot(host);
  act(() => root.render(<MantineProvider theme={theme}>{node}</MantineProvider>));
  const unmount = () => act(() => root.unmount());
  unmounts.push(unmount);
  return { host, root };
}

const click = (el: Element | null | undefined) => {
  if (!el) throw new Error("element not found");
  act(() => void el.dispatchEvent(new MouseEvent("click", { bubbles: true })));
};

function feeds(): FullState["feeds"] {
  const f: FeedSnapshot = {
    name: "x", refreshIntervalSec: 5, lastSuccessTs: 0, lastAttemptTs: 0, lastDurationSec: 0,
    ageSec: 0, broken: false, warming: false, error: null, data: null,
  };
  const out = {} as FullState["feeds"];
  for (const n of FEED_ORDER) out[n] = { ...f, name: n };
  return out;
}

function row(rowId: string, over: Partial<BoardRow> = {}): BoardRow {
  return {
    rowKind: "session",
    rowId,
    status: "live",
    pinKey: "local|work|" + rowId,
    derived: {
      paneId: "w:" + rowId, paneIdSanitized: "w", label: rowId, cwd: "/work/" + rowId, focused: false,
      hookState: "working", hookSinceSec: 5, herdrStatus: "working", disagree: false, hasHookData: true,
      screenState: "WORKING",
    },
    values: {},
    ...over,
  };
}

const pin = (name: string, at = 1): Pin => ({ key: "local|work|" + name, name, machine: "local", project: "work", pinnedAt: at });

function ny(label: string, paneId: string, kind: NeedsYouRow["kind"] = "question"): NeedsYouRow {
  return { kind, urgency: 1, label, paneId, detail: "Which one?", sinceSec: 5, identity: null };
}

function state(needsYou: NeedsYouRow[], pins: Pin[]): FullState {
  return {
    serverTimeTs: 1000,
    feeds: feeds(),
    computed: { needsYou, agents: [], disagreementCount: 0, residueCount: 0, sleepingSessions: [] },
    pins,
  };
}

function stubApi(rows: BoardRow[], pinsReply: (body: any) => { status: number; json: unknown } = () => ({ status: 200, json: { ok: true, pins: [] } })) {
  const posts: { url: string; body: any }[] = [];
  globalThis.fetch = (async (url: unknown, init?: { body?: string }) => {
    const u = String(url);
    const body = init?.body ? JSON.parse(init.body) : null;
    if (body) posts.push({ url: u, body });
    if (u === "/api/pins") {
      const r = pinsReply(body);
      return { ok: r.status < 400, status: r.status, json: async () => r.json } as Response;
    }
    const json = u.startsWith("/api/board") ? { rowKind: "session", properties: [], rows } : { ok: true };
    return { ok: true, status: 200, json: async () => json } as Response;
  }) as typeof fetch;
  return posts;
}

describe("pins model", () => {
  test("applyPinAction: newest first, idempotent, refuses past the cap", () => {
    const a = pin("a", 1);
    const one = applyPinAction([a], "pin", "local|work|b", "b", 2)!;
    expect(one.map((p) => p.key)).toEqual(["local|work|b", "local|work|a"]);
    expect(one[0]).toMatchObject({ machine: "local", project: "work", name: "b" });
    expect(applyPinAction(one, "pin", a.key, "a", 3)).toBe(one);
    expect(applyPinAction(one, "unpin", a.key, "a", 3)!.map((p) => p.key)).toEqual(["local|work|b"]);
    expect(applyPinAction([a], "unpin", "local|work|zz", "zz", 3)).toEqual([a]);
    const full = Array.from({ length: MAX_PINS }, (_, i) => pin("p" + i));
    expect(applyPinAction(full, "pin", "local|work|new", "new", 9)).toBeNull();
  });

  test("pinnedEntries: live beats lingering ended, needs-you attached, gone pin kept", () => {
    const ended = row("x", { rowId: "old", status: "ended", pinKey: "local|work|x" });
    const live = row("x", { rowId: "new", pinKey: "local|work|x" });
    const agents = buildAgents([ended, live, row("y")], { excludeInbox: false }, [], 1000);
    const entries = pinnedEntries([pin("x"), pin("y"), pin("gone")], agents, [ny("y", "w:y")]);
    expect(entries.map((e) => e.agent?.rowId ?? null)).toEqual(["new", "y", null]);
    expect(entries.map((e) => e.needs?.paneId ?? null)).toEqual([null, "w:y", null]);
    expect(notRunningText(pin("gone"))).toBe("Not running · work");
    expect(notRunningText({ ...pin("g"), machine: "air" })).toBe("Not running · air · work");
  });

  test("a Desktop row's prompt matches by session id; ended rows never claim a prompt", () => {
    const desk = row("d", { derived: { ...row("d").derived, paneId: null } });
    const agents = buildAgents([desk], { excludeInbox: false }, [], 1000);
    const n = { ...ny("d", "", "blocked"), paneId: null, agentSession: "d" };
    expect(pinnedEntries([pin("d")], agents, [n])[0].needs).toBe(n);
    const endedAgents = buildAgents([row("e", { status: "ended" })], { excludeInbox: false }, [], 1000);
    expect(pinnedEntries([pin("e")], endedAgents, [ny("e", "w:e")])[0].needs).toBeNull();
  });
});

describe("phone home screen", () => {
  test("Pinned section leads; a pinned agent that needs you is not listed twice; a gone pin is dimmed", async () => {
    stubApi([row("alpha"), row("beta")]);
    const s = state([ny("beta", "w:beta"), ny("other", "w:other")], [pin("alpha", 3), pin("beta", 2), pin("gone", 1)]);
    const m = mount(<ToastProvider><PinsProvider serverPins={s.pins}><PhoneShell state={s} /></PinsProvider></ToastProvider>);
    await settle();
    const sections = [...m.host.querySelectorAll("[data-section]")].map((x) => x.getAttribute("data-section"));
    expect(sections).toEqual(["pinned", "needsYou"]);
    const pinnedNames = [...m.host.querySelectorAll('[data-section="pinned"] .ui-row__name')].map((n) => n.textContent);
    expect(pinnedNames).toEqual(["alpha", "beta", "gone"]);
    // beta waits on you: needs-you tint on its pinned row, and not again under Questions.
    expect(m.host.querySelector('[data-pin="local|work|beta"] .ui-row')?.hasAttribute("data-needs-you")).toBe(true);
    const questions = [...m.host.querySelectorAll('[data-section="needsYou"] .ui-row__name')].map((n) => n.textContent);
    expect(questions).toEqual(["other"]);
    const gone = m.host.querySelector('[data-pin="local|work|gone"] .ui-row')!;
    expect(gone.hasAttribute("data-dim")).toBe(true);
    expect(gone.textContent).toContain("Not running");
    expect(m.host.querySelectorAll('[data-section="pinned"] [aria-label="Pinned"]').length).toBe(3);
  });

  test("swipe Unpin removes the row at once and POSTs unpin", async () => {
    const posts = stubApi([row("alpha")], () => ({ status: 200, json: { ok: true, pins: [] } }));
    const s = state([], [pin("alpha")]);
    const m = mount(<ToastProvider><PinsProvider serverPins={s.pins}><PhoneShell state={s} /></PinsProvider></ToastProvider>);
    await settle();
    click([...m.host.querySelectorAll('[data-section="pinned"] .ui-swipe__action')].find((b) => b.textContent === "Unpin"));
    await settle();
    expect(posts.find((p) => p.url === "/api/pins")?.body).toEqual({ action: "unpin", key: "local|work|alpha", name: "alpha" });
    expect(m.host.querySelector('[data-section="pinned"]')).toBeNull();
    expect(m.host.querySelector('[data-testid="inbox-empty"]')).not.toBeNull();
  });

  test("no pins: home screen unchanged (no Pinned section)", async () => {
    stubApi([]);
    const s = state([], []);
    const m = mount(<ToastProvider><PinsProvider serverPins={s.pins}><PhoneShell state={s} /></PinsProvider></ToastProvider>);
    await settle();
    expect(m.host.querySelector('[data-section="pinned"]')).toBeNull();
    expect(m.host.querySelector('[data-testid="inbox-empty"]')).not.toBeNull();
  });
});

describe("sheet menu Pin", () => {
  function sheet(r: BoardRow, pins: Pin[], toasts: string[]) {
    return (
      <PinsProvider serverPins={pins}>
        <PhoneSheet row={r} properties={[]} onClose={() => {}} onToast={(m) => toasts.push(m)} onRefetch={() => {}} />
      </PinsProvider>
    );
  }

  test("Pin to top POSTs the row's pinKey and label; menu then says Unpin", async () => {
    const posts = stubApi([], (b) => ({ status: 200, json: { ok: true, pins: [{ ...pin("alpha"), key: b.key }] } }));
    mount(sheet(row("alpha"), [], []));
    await settle();
    click(document.querySelector('button[aria-label="More actions"]'));
    click([...document.querySelectorAll('[role="menuitem"]')].find((b) => b.textContent === "Pin to top"));
    await settle();
    expect(posts.find((p) => p.url === "/api/pins")?.body).toEqual({ action: "pin", key: "local|work|alpha", name: "alpha" });
    click(document.querySelector('button[aria-label="More actions"]'));
    expect([...document.querySelectorAll('[role="menuitem"]')].some((b) => b.textContent === "Unpin")).toBe(true);
  });

  test("an ended row's sheet offers only the pin", async () => {
    stubApi([]);
    const r = row("old", { status: "ended", actions: { close: { enabled: true, needsConfirm: false, reason: "" } } });
    mount(sheet(r, [], []));
    await settle();
    click(document.querySelector('button[aria-label="More actions"]'));
    expect([...document.querySelectorAll('[role="menuitem"]')].map((b) => b.textContent)).toEqual(["Pin to top"]);
  });

  test("refused pin rolls back and says why", async () => {
    stubApi([], () => ({ status: 409, json: { ok: false, code: "pin-limit", error: "at most 8 pinned agents; unpin one first", pins: [] } }));
    const toasts: string[] = [];
    mount(sheet(row("alpha"), [], toasts));
    await settle();
    click(document.querySelector('button[aria-label="More actions"]'));
    click([...document.querySelectorAll('[role="menuitem"]')].find((b) => b.textContent === "Pin to top"));
    await settle();
    expect(toasts).toEqual(["Pin failed: at most 8 pinned agents; unpin one first"]);
    click(document.querySelector('button[aria-label="More actions"]'));
    expect([...document.querySelectorAll('[role="menuitem"]')].some((b) => b.textContent === "Pin to top")).toBe(true);
  });

  test("offline: pin rolls back with a visible error", async () => {
    globalThis.fetch = (async () => {
      throw new Error("network down");
    }) as unknown as typeof fetch;
    const toasts: string[] = [];
    mount(sheet(row("alpha"), [], toasts));
    await settle();
    click(document.querySelector('button[aria-label="More actions"]'));
    click([...document.querySelectorAll('[role="menuitem"]')].find((b) => b.textContent === "Pin to top"));
    await settle();
    expect(toasts[0]).toStartWith("Pin failed:");
    click(document.querySelector('button[aria-label="More actions"]'));
    expect([...document.querySelectorAll('[role="menuitem"]')].some((b) => b.textContent === "Pin to top")).toBe(true);
  });
});
