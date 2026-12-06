// Iconography rule (skill indie-design, references/iconography.md): no emoji in
// the UI. Icons come from Lucide through ui/Icon.tsx (one meaning map, token
// sizes), so the same concept shows the same glyph in every portfolio app.
import { describe, expect, test } from "bun:test";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { renderToStaticMarkup } from "react-dom/server";
import { Icon, ICONS } from "../ui/Icon";

const SRC = join(import.meta.dir, "..");
// Emoji = Extended_Pictographic, or any glyph forced to emoji style (U+FE0F).
// Plain text glyphs stay allowed: (c) (R) (TM), arrows, box drawing, ballot boxes.
const PLAIN = /[©®™←-⇿☐-☒▪▫▶◀◻-◾★➡⤴⤵⬅-⬇]/u;
const EMOJI = /\p{Extended_Pictographic}️?|\S️/gu;
const stripComments = (s: string) => s.replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, " ")).replace(/(^|[^:])\/\/.*$/gm, "$1");

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return name === "__tests__" ? [] : files(path);
    return /\.(css|tsx?)$/.test(name) ? [path] : [];
  });
}

describe("iconography", () => {
  test("no emoji in src/ (use <Icon name=…/> or words)", () => {
    const hits: string[] = [];
    for (const file of files(SRC)) {
      stripComments(readFileSync(file, "utf8")).split("\n").forEach((line, i) => {
        if (line.includes("indie-design: allow")) return;
        for (const m of line.matchAll(EMOJI)) {
          if (!m[0].endsWith("️") && PLAIN.test(m[0])) continue;
          hits.push(`${relative(SRC, file)}:${i + 1}: ${m[0]}`);
        }
      });
    }
    expect(hits).toEqual([]);
  });

  test("the detector catches emoji and spares plain glyphs", () => {
    const found = (s: string) => [...s.matchAll(EMOJI)].filter((m) => m[0].endsWith("️") || !PLAIN.test(m[0])).length;
    expect(found("\u{1F916} sent")).toBe(1);
    expect(found("⚠️ careful")).toBe(1);
    expect(found("⏳ queued")).toBe(1);
    expect(found("© ™ → ☐ ✓ × …")).toBe(0);
  });

  test("Icon renders a decorative Lucide svg at the token size and stroke", () => {
    const html = renderToStaticMarkup(<Icon name="close" />);
    expect(html).toContain("<svg");
    expect(html).toContain('width="16"');
    expect(html).toContain('stroke-width="1.5"');
    expect(html).toContain('aria-hidden="true"');
    const small = renderToStaticMarkup(<Icon name="done" size="sm" tone="run" />);
    expect(small).toContain('width="14"');
    expect(small).toContain('stroke-width="2"');
    expect(small).toContain("ui-icon--run");
    const named = renderToStaticMarkup(<Icon name="blocked" label="Blocked" />);
    expect(named).toContain('aria-label="Blocked"');
    expect(named).not.toContain("aria-hidden");
  });

  test("the meaning map covers the shared concepts", () => {
    for (const k of ["send", "back", "close", "allow", "deny", "running", "waiting", "error", "settings", "search"]) {
      expect(ICONS).toHaveProperty(k);
    }
  });
});
