/** Pinned agents: pure logic (no React), shared by the phone home screen and the
 *  desktop board. The server owns the list (server/lib/session_pins.py) and stamps
 *  `pinKey` on rows; this side only matches keys and predicts a write's result. */
import type { NeedsYouRow, Pin } from "./types";
import type { PhoneAgent } from "./components/phone/phoneModel";

/** Server cap (session_pins.MAX_PINS); the server still has the last word. */
export const MAX_PINS = 8;

export type PinAction = "pin" | "unpin";

/** The list a write will produce, applied at once (optimistic). Mirrors the
 *  server: newest first, pinning a pinned key keeps its place, unpinning a
 *  missing key is a no-op. Null = the server would refuse (limit). */
export function applyPinAction(pins: Pin[], action: PinAction, key: string, name: string, now: number): Pin[] | null {
  const has = pins.some((p) => p.key === key);
  if (action === "unpin") return has ? pins.filter((p) => p.key !== key) : pins;
  if (has) return pins;
  if (pins.length >= MAX_PINS) return null;
  const [machine = "", project = ""] = key.split("|");
  return [{ key, name, machine, project, pinnedAt: now }, ...pins];
}

export function samePins(a: Pin[], b: Pin[]): boolean {
  return a.length === b.length && a.every((p, i) => p.key === b[i].key);
}

export interface PinnedEntry {
  pin: Pin;
  /** The session shown for this pin; null = not running anywhere we can see. */
  agent: PhoneAgent | null;
  /** Its waiting prompt, when it needs you (the row then answers like the Inbox). */
  needs: NeedsYouRow | null;
}

const LIVE = new Set(["working", "finished", "parked"]);

/** One entry per pin, in pin order. `agents` must include sessions that need you
 *  (build them with no Inbox exclusion). A name shared by a lingering ended row
 *  and its restarted live pane shows the live one; failing that a sleeping
 *  Desktop session, then the ended row. */
export function pinnedEntries(pins: Pin[], agents: PhoneAgent[], needsYou: NeedsYouRow[]): PinnedEntry[] {
  return pins.map((pin) => {
    const matches = agents.filter((a) => a.pinKey === pin.key);
    const agent =
      matches.find((a) => LIVE.has(a.bucket)) ??
      matches.find((a) => a.bucket === "sleeping") ??
      matches[0] ??
      null;
    const paneId = agent?.row?.derived.paneId ?? null;
    const rowId = agent?.row?.rowId ?? null;
    // A sleeping Desktop session that ended on a question has a prompt too (`asleep` entry).
    const waits = agent && (LIVE.has(agent.bucket) || agent.bucket === "sleeping");
    const needs = waits
      ? needsYou.find(
          (n) =>
            n.kind !== "feed-broken" &&
            n.section !== "parked" &&
            ((n.rowId && n.rowId === agent.rowId) ||
              (paneId && n.paneId === paneId) ||
              (rowId && n.agentSession === rowId)),
        ) ?? null
      : null;
    return { pin, agent, needs };
  });
}

/** Subtitle for a pin whose session is gone. */
export function notRunningText(pin: Pin): string {
  return ["Not running", pin.machine !== "local" ? pin.machine : null, pin.project || null].filter(Boolean).join(" · ");
}
