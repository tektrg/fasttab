import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import type { Pin } from "./types";
import { applyPinAction, MAX_PINS, samePins, type PinAction } from "./pins";
import { pinsAction } from "./api";

export interface PinsApi {
  /** Pinned agents, newest first: the server's list with a pending write applied. */
  pins: Pin[];
  isPinned: (key: string | null | undefined) => boolean;
  /** Pin or unpin; resolves to an error message (already rolled back) or null. */
  toggle: (key: string, name: string) => Promise<string | null>;
}

const PinsContext = createContext<PinsApi | null>(null);

/** How long an applied write may wait for the state push to agree before the
 *  push wins again (one push is 2s; a slow phone link gets a few). */
const SETTLE_MS = 8000;

/** One pin list for the whole page. `serverPins` is the latest state push
 *  (`FullState.pins`); a write shows at once and rolls back if the server refuses. */
export function PinsProvider({ serverPins, children }: { serverPins: Pin[] | undefined; children: ReactNode }) {
  const server = serverPins ?? [];
  const [override, setOverride] = useState<{ pins: Pin[]; until: number } | null>(null);
  const latest = useRef<Pin[]>(server);
  const pins = override && Date.now() < override.until ? override.pins : server;
  latest.current = pins;

  // The push caught up (or the wait ran out): the server's list is the truth again.
  useEffect(() => {
    if (override && (samePins(override.pins, server) || Date.now() >= override.until)) setOverride(null);
  }, [server, override]);

  const toggle = useCallback(async (key: string, name: string) => {
    const before = latest.current;
    const action: PinAction = before.some((p) => p.key === key) ? "unpin" : "pin";
    const next = applyPinAction(before, action, key, name, Date.now() / 1000);
    if (!next) return `At most ${MAX_PINS} pinned agents. Unpin one first.`;
    setOverride({ pins: next, until: Date.now() + SETTLE_MS });
    const res = await pinsAction(action, key, name);
    if (res.ok && res.pins) {
      setOverride({ pins: res.pins, until: Date.now() + SETTLE_MS });
      return null;
    }
    setOverride(res.pins ? { pins: res.pins, until: Date.now() + SETTLE_MS } : null);
    return `${action === "pin" ? "Pin" : "Unpin"} failed: ${res.error || "no answer from the dashboard"}`;
  }, []);

  const api = useMemo<PinsApi>(
    () => ({ pins, isPinned: (k) => !!k && pins.some((p) => p.key === k), toggle }),
    [pins, toggle],
  );
  return <PinsContext.Provider value={api}>{children}</PinsContext.Provider>;
}

/** Null outside a provider (isolated component tests): pin controls hide. */
export function usePins(): PinsApi | null {
  return useContext(PinsContext);
}
