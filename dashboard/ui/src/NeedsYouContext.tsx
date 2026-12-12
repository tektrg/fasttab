import { createContext, useContext, type ReactNode } from "react";
import type { BoardRow, NeedsYouRow } from "./types";

/** The latest `computed.needsYou` (2s state push), for row details: a row's
 *  question lives on its needs-you entry (server-built), not on the board row. */
const NeedsYouContext = createContext<NeedsYouRow[]>([]);

export function NeedsYouProvider({ entries, children }: { entries: NeedsYouRow[] | undefined; children: ReactNode }) {
  return <NeedsYouContext.Provider value={entries ?? []}>{children}</NeedsYouContext.Provider>;
}

/** The needs-you entry for a board row: matched by the server's `rowId`
 *  (needs_you_sections.annotate), else by pane. Null when nothing waits. */
export function useNeedsYouEntry(row: BoardRow | null): NeedsYouRow | null {
  const entries = useContext(NeedsYouContext);
  if (!row) return null;
  const paneId = row.derived?.paneId || null;
  return (
    entries.find((e) => e.kind !== "feed-broken" && e.rowId && e.rowId === row.rowId) ??
    (paneId ? entries.find((e) => e.kind !== "feed-broken" && e.paneId === paneId) : undefined) ??
    null
  );
}
