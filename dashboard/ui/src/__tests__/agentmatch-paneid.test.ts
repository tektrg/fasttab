/** Search by herdr pane id, against the fixture the Mac app's matcher also runs
 *  (AgentBarTests PaneIdSearchTests). This copy must stay byte-identical to
 *  Tests/AgentBarTests/Fixtures/pane-id-search.json. */
import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { filterAgents, matchesQuery, paneIdFit, type SearchableAgent } from "../agentMatch";
import { agentSearchable, matchedPaneChip, needsYouSearchable, type PhoneAgent } from "../components/phone/phoneModel";
import type { NeedsYouRow } from "../types";

const raw = readFileSync(join(import.meta.dir, "fixtures", "pane-id-search.json"), "utf8");
const fx = JSON.parse(raw) as {
  rows: (SearchableAgent & { name: string })[];
  cases: { query: string; matches: [string, string | null][] }[];
};

describe("agentMatch: pane id search (shared fixture)", () => {
  test("fixture is a byte copy of the Swift one", () => {
    const swift = readFileSync(join(import.meta.dir, "../../../../Tests/AgentBarTests/Fixtures/pane-id-search.json"), "utf8");
    expect(raw).toBe(swift);
  });

  for (const c of fx.cases) {
    test(`query ${JSON.stringify(c.query)}`, () => {
      const got = filterAgents(fx.rows, c.query).map((r) => [r.name, paneIdFit(r, c.query)]);
      expect(got).toEqual(c.matches);
    });
  }

  test("a row without ids only matches by text", () => {
    expect(matchesQuery({ name: "desktop", paneId: null }, "p6")).toBe(false);
    expect(paneIdFit({ name: "desktop" }, "p6")).toBeNull();
  });
});

describe("agentMatch: pane id reaches the searchable rows", () => {
  test("phone agents carry the board row's pane and tab id", () => {
    const a = {
      name: "beta", subtitle: "", cwd: null, machine: "oracle", bucket: "working",
      row: { derived: { paneId: "oracle:w4:p6", tabId: "w4:t6" } },
    } as unknown as PhoneAgent;
    const s = agentSearchable(a);
    expect(s.paneId).toBe("oracle:w4:p6");
    expect(matchesQuery(s, "oracle w4:p6")).toBe(true);
    expect(matchesQuery(s, "t6")).toBe(true);
  });

  test("the row shows its pane id only when the id matched", () => {
    const a = {
      name: "beta", subtitle: "", cwd: null, machine: "oracle", bucket: "working",
      row: { derived: { paneId: "oracle:w4:p6", tabId: "w4:t6" } },
    } as unknown as PhoneAgent;
    expect(matchedPaneChip(a, "p6")).toBe("w4:p6");
    expect(matchedPaneChip(a, "beta")).toBeNull();
    expect(matchedPaneChip(a, "")).toBeNull();
    const local = { ...a, machine: "local", row: { derived: { paneId: "w4:p6" } } } as unknown as PhoneAgent;
    expect(matchedPaneChip(local, "w4:p6")).toBe("w4:p6");
  });

  test("desktop needs-you rows match their pane id", () => {
    const n = { label: "alpha", paneId: "w4:p6", detail: "asks", machine: "local" } as unknown as NeedsYouRow;
    expect(paneIdFit(needsYouSearchable(n), "p6")).toBe("partial");
    expect(matchesQuery(needsYouSearchable(n), "w4:p6")).toBe(true);
  });
});
