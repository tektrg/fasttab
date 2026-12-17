/** Shared "type to filter" matcher for the agent list (phone inbox, and any
 *  desktop search box that reuses it — one matcher, not a duplicate per
 *  surface). Case- and diacritic-insensitive, multi-word AND: every
 *  whitespace-separated word in the query must appear somewhere in the
 *  agent's searchable fields, in any order. */
export interface SearchableAgent {
  name: string;
  machine?: string | null;
  project?: string | null;
  status?: string | null;
  latestLine?: string | null;
  /** herdr pane id: "w4:p6", or "oracle:w4:p6" for a row on another machine. */
  paneId?: string | null;
  /** herdr tab id ("w4:t6"); a remote row's comes without its machine. */
  tabId?: string | null;
}

/** How a query word named the row's herdr ids: the whole pane/tab id ("w4:p6",
 *  "oracle:w4:p6", "w4:t6") or just its pane/tab part ("p6", never "p61"). */
export type PaneIdFit = "exact" | "partial";

const FIT_RANK: Record<PaneIdFit, number> = { exact: 2, partial: 1 };

/** A row's ids, lowercased; `machine` null for a local pane. Mirrors
 *  `PaneIdSearch.Ids` (Swift) and the server's `split_pane_key`. */
function rowIds(agent: SearchableAgent): { machine: string | null; ids: string[] } {
  let pane = (agent.paneId || "").toLowerCase();
  let machine: string | null = null;
  const colon = pane.indexOf(":");
  if (colon > 0) {
    const prefix = pane.slice(0, colon);
    if (prefix === "local") pane = pane.slice(colon + 1);
    else if (!/^(w[0-9a-z]+|p_?[0-9a-z]+|t[0-9a-z]+)$/.test(prefix)) {
      machine = prefix;
      pane = pane.slice(colon + 1);
    }
  }
  let tab = (agent.tabId || "").toLowerCase();
  if (machine && tab.startsWith(machine + ":")) tab = tab.slice(machine.length + 1);
  return { machine, ids: [pane, tab].filter(Boolean) };
}

function wordFit(word: string, row: { machine: string | null; ids: string[] }): PaneIdFit | null {
  for (const id of row.ids) {
    if (word === id || (row.machine && word === row.machine + ":" + id)) return "exact";
  }
  for (const id of row.ids) {
    if (id.includes(":") && word === id.slice(id.lastIndexOf(":") + 1)) return "partial";
  }
  return null;
}

/** Whitespace-only words, lowercased: "w4:p6" stays one word. */
function idWords(query: string): string[] {
  return query.toLowerCase().trim().split(/\s+/).filter(Boolean);
}

/** The best way any query word named the row's pane/tab id, or null. Used to
 *  rank such rows first and to show the id on them (so the user sees why). */
export function paneIdFit(agent: SearchableAgent, query: string): PaneIdFit | null {
  const row = rowIds(agent);
  if (row.ids.length === 0) return null;
  let best: PaneIdFit | null = null;
  for (const w of idWords(query)) {
    const fit = wordFit(w, row);
    if (fit && (!best || FIT_RANK[fit] > FIT_RANK[best])) best = fit;
  }
  return best;
}

function normalize(s: string): string {
  return s
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "") // strip combining diacritics
    .toLowerCase();
}

/** Splits a raw query into the AND-ed search words (empty query → no words,
 *  meaning "match everything"). Exported so a search box can decide whether
 *  it currently has an active filter. */
export function queryWords(query: string): string[] {
  return normalize(query).trim().split(/\s+/).filter(Boolean);
}

/** A word that names the row's pane/tab id (`paneIdFit`) counts as found;
 *  every other word must appear in the row's text. */
export function matchesQuery(agent: SearchableAgent, query: string): boolean {
  const words = queryWords(query);
  if (words.length === 0) return true;
  const haystack = normalize(
    [agent.name, agent.machine, agent.project, agent.status, agent.latestLine]
      .filter((v): v is string => !!v)
      .join(" \n "),
  );
  const row = rowIds(agent);
  return words.every((w) => haystack.includes(w) || (row.ids.length > 0 && wordFit(w, row) !== null));
}

/** Matching rows; those found by their pane id first (exact before partial),
 *  otherwise in the given order. */
export function filterAgents<T extends SearchableAgent>(agents: T[], query: string): T[] {
  const words = queryWords(query);
  if (words.length === 0) return agents;
  return agents
    .filter((a) => matchesQuery(a, query))
    .map((a, i) => {
      const fit = paneIdFit(a, query);
      return { a, i, r: fit ? FIT_RANK[fit] : 0 };
    })
    .sort((x, y) => y.r - x.r || x.i - y.i)
    .map((x) => x.a);
}
