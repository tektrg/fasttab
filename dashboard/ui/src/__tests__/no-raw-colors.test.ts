// Colors come only from the portfolio design system (@tektrg/design-tokens,
// aliased in src/index.css). A raw hex/rgb/hsl literal in app code drifts
// from the shared tokens and breaks dark mode, so it fails here.
import { describe, expect, test } from "bun:test";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";

const SRC = join(import.meta.dir, "..");
const RAW_COLOR = /#[0-9a-fA-F]{3,8}\b|\b(?:rgba?|hsla?)\(/g;

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return name === "__tests__" ? [] : files(path);
    return /\.(css|tsx?)$/.test(name) ? [path] : [];
  });
}

describe("design tokens", () => {
  test("no raw color literals in src/ (use var(--…) aliases or indieTokens)", () => {
    const hits: string[] = [];
    for (const file of files(SRC)) {
      readFileSync(file, "utf8").split("\n").forEach((line, i) => {
        for (const m of line.matchAll(RAW_COLOR)) hits.push(`${relative(SRC, file)}:${i + 1}: ${m[0]}`);
      });
    }
    expect(hits).toEqual([]);
  });

  test("index.css aliases the shared tokens", () => {
    const css = readFileSync(join(SRC, "index.css"), "utf8");
    expect(css).toContain("--canvas: var(--indie-surface-canvas)");
    expect(css).toContain("--need: var(--indie-status-need)");
  });
});
