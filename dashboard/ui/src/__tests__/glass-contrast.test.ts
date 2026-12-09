// Glass controls (ui/glass.css): owner rule "glass on things you press, solid
// on things you read" (skill indie-design references/glass-and-materials.md).
// 1. Contrast lives in the tint: text on every glass control passes WCAG AA
//    (4.5:1) against the tint blended over each surface it can sit on, in
//    light and dark, at the alphas glass.css actually uses.
// 2. Reading surfaces never get glass: only allow-listed control selectors
//    may use the glass material.
// 3. Answer / choice options are read before they are picked: solid, never
//    glass (ui/choice.css), on phone and desktop.
import { describe, expect, test } from "bun:test";
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { indieTokens } from "@tektrg/design-tokens";
import { glassButtonVars } from "../theme";

const SRC = join(import.meta.dir, "..");
const glassCss = readFileSync(join(SRC, "ui/glass.css"), "utf8");

function rootPercent(name: string): number {
  const m = glassCss.match(new RegExp(`--${name}:\\s*(\\d+)%`));
  if (!m) throw new Error(`--${name} not found in glass.css`);
  return Number(m[1]) / 100;
}
const NEUTRAL_ALPHA = rootPercent("glass-alpha");
const PROMINENT_ALPHA = rootPercent("glass-prominent-alpha");

type RGB = [number, number, number];
function hex(c: string): RGB {
  const h = c.replace("#", "");
  return [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16)) as RGB;
}
const mix = (top: RGB, under: RGB, a: number): RGB => top.map((v, i) => v * a + under[i] * (1 - a)) as RGB;
function lum([r, g, b]: RGB): number {
  const f = (v: number) => { const s = v / 255; return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4; };
  return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
}
function contrast(a: RGB, b: RGB): number {
  const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p);
  return (x + 0.05) / (y + 0.05);
}

const SCHEMES = ["light", "dark"] as const;
// Surfaces a control can sit on (the reading surfaces stay solid).
const UNDER = ["surface.canvas", "surface.raised", "surface.sunken", "surface.page"] as const;

describe("glass controls keep AA contrast via the tint", () => {
  for (const scheme of SCHEMES) {
    const c = indieTokens.color[scheme] as Record<string, string>;
    const accent = indieTokens.accentPresets.cobalt[scheme];
    for (const under of UNDER) {
      const base = hex(c[under]);
      test(`${scheme} · on ${under}`, () => {
        const neutral = mix(hex(c["surface.raised"]), base, NEUTRAL_ALPHA);
        // Neutral glass: label, secondary label (icon buttons, chips), destructive label.
        for (const text of ["text.primary", "text.secondary", "status.need"]) {
          expect(contrast(hex(c[text]), neutral)).toBeGreaterThanOrEqual(4.5);
        }
        // Prominent: accent (Allow / Send / primary), need (destructive confirm), ask.
        const prominent: Array<[string, string]> = [
          [accent.default, accent.on],
          [c["status.need"], c["text.inverse"]],
          [c["status.ask"], c["surface.raised"]],
        ];
        for (const [tint, on] of prominent) {
          expect(contrast(hex(on), mix(hex(tint), base, PROMINENT_ALPHA))).toBeGreaterThanOrEqual(4.5);
        }
      });
    }
  }
});

describe("Mantine buttons map onto the glass primitive", () => {
  test("filled = prominent accent glass; red filled = need tint", () => {
    expect(glassButtonVars(undefined, undefined)["--button-bg"]).toContain("var(--accent)");
    expect(glassButtonVars("filled", "green")["--button-color"]).toBe("var(--on-accent)");
    expect(glassButtonVars("filled", "red")["--button-bg"]).toContain("var(--need)");
  });
  test("light/outline/subtle/default = neutral glass", () => {
    for (const v of ["light", "outline", "subtle", "default"]) {
      expect(glassButtonVars(v, "green")["--button-bg"]).toBe("var(--glass-bg)");
    }
    expect(glassButtonVars("subtle", "red")["--button-color"]).toBe("var(--need)");
  });
  test("other variants keep Mantine's look", () => {
    expect(glassButtonVars("transparent", undefined)).toEqual({});
  });
});

// Every CSS rule that uses the glass material must target a control.
const CONTROL_SELECTORS = [
  ":root", ".ui-glass", ".ui-btn", ".ui-icon-btn", ".phone-chip", ".phone-new-session",
  ".linkchip", ".image-attach-button", ".voice-button", ".mmz-toolbar",
  ".mantine-Button-root", ".mantine-Chip-label", ".mantine-SegmentedControl-root",
];
const GLASS_USE = /backdrop-filter|var\(--glass-(?:bg|filter)\b/;

function cssFiles(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) return name === "__tests__" ? [] : cssFiles(p);
    return name.endsWith(".css") ? [p] : [];
  });
}

describe("reading surfaces stay solid", () => {
  test("glass material only on allow-listed control selectors", () => {
    const offenders: string[] = [];
    for (const file of cssFiles(SRC)) {
      const css = readFileSync(file, "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
      for (const m of css.matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
        if (!GLASS_USE.test(m[2])) continue;
        for (const sel of m[1].split(",").map((s) => s.trim()).filter(Boolean)) {
          if (!CONTROL_SELECTORS.some((c) => sel === c || sel.startsWith(c) || sel.startsWith(`${c}[`) || sel.includes(` ${c}`))) {
            offenders.push(`${relative(SRC, file)}: ${sel}`);
          }
        }
      }
    }
    expect(offenders).toEqual([]);
  });
});

// Answer / choice options (owner rule 2026-12-09): a list you read before you
// pick, so SOLID — never the glass material, in any rule that targets them.
const CHOICE_CLASSES = ["ui-option", "ui-choice", "ui-choice-chip"];
const targetsChoice = (sel: string) =>
  CHOICE_CLASSES.some((c) => new RegExp(`\\.${c}(?![\\w-])`).test(sel.replace(/:not\([^)]*\)/g, "")));

describe("answer and choice options stay solid", () => {
  test("no CSS rule that targets an option uses glass", () => {
    const offenders: string[] = [];
    let seen = 0;
    for (const file of cssFiles(SRC)) {
      const css = readFileSync(file, "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
      for (const m of css.matchAll(/([^{}]+)\{([^{}]*)\}/g)) {
        const sels = m[1].split(",").map((s) => s.trim()).filter(targetsChoice);
        if (!sels.length) continue;
        seen++;
        if (GLASS_USE.test(m[2])) offenders.push(...sels.map((sel) => `${relative(SRC, file)}: ${sel}`));
      }
    }
    expect(seen).toBeGreaterThan(5); // the rules exist (phone options, choice buttons, choice chips)
    expect(offenders).toEqual([]);
  });
  test("option selectors are not on the glass allow-list", () => {
    for (const c of CHOICE_CLASSES) expect(CONTROL_SELECTORS).not.toContain(`.${c}`);
  });
  test("Mantine chip glass skips answer-option chips", () => {
    const css = glassCss.replace(/\/\*[\s\S]*?\*\//g, "");
    const chipSelectors = [...css.matchAll(/([^{}]+)\{[^{}]*\}/g)]
      .flatMap((m) => m[1].split(",").map((s) => s.trim()))
      .filter((sel) => sel.includes(".mantine-Chip-label"));
    expect(chipSelectors.length).toBeGreaterThan(0);
    for (const sel of chipSelectors) expect(sel).toContain(":not(.ui-choice-chip)");
  });
});

// Pane question card (NeedsYou QuestionBox): each option sits in ONE sunken
// box (.appr-opt); the chip inside is a flat row, so no second outline.
describe("pane question options: one outline per option", () => {
  const strip = (f: string) => readFileSync(join(SRC, f), "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
  test("the chip inside the box is flat (no border, no fill)", () => {
    const tsx = readFileSync(join(SRC, "components/NeedsYou.tsx"), "utf8");
    expect(tsx).toContain('className="ui-choice-chip ui-choice-chip--row"');
    const rule = strip("ui/choice.css").match(/\.ui-choice-chip--row \.mantine-Chip-label\[data-checked\]\s*\{([^}]*)\}/);
    expect(rule?.[1]).toMatch(/background:\s*transparent/);
    expect(rule?.[1]).toMatch(/border-color:\s*transparent/);
    expect(rule?.[1]).toMatch(/box-shadow:\s*none/);
    expect(rule?.[1]).toMatch(/min-height:\s*var\(--indie-control-height-regular\)/);
  });
  test("the box owns border, accent-tinted hover/selected and the focus ring", () => {
    const css = strip("index.css");
    expect(css).toMatch(/\.appr-opts \.appr-opt \{[^}]*border: 1px solid var\(--hair\)[^}]*background: var\(--sunken\)/);
    expect(css).toMatch(/\.appr-opt-sel \{[^}]*background: color-mix\(in srgb, var\(--accent\)/);
    expect(css).toMatch(/\.appr-opt:not\(\.appr-opt-sel\):hover \{[^}]*var\(--accent\)/);
    expect(css).toMatch(/\.appr-opt:has\(\.mantine-Chip-input:focus-visible\) \{[^}]*outline: 2px solid var\(--focus\)/);
  });
});

// Controls in one row share one height (owner rule 2026-12-09): the row
// height comes from the shared control-height tokens, never a magic number.
describe("one control height per row", () => {
  const rowCss = readFileSync(join(SRC, "ui/controlRow.css"), "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
  test("each density reads a control-height token", () => {
    expect(rowCss).toMatch(/\.ui-control-row\s*\{\s*--control-h:\s*var\(--indie-control-height-regular\)/);
    expect(rowCss).toMatch(/\[data-density="compact"\]\s*\{\s*--control-h:\s*var\(--indie-control-height-compact\)/);
    expect(rowCss).toMatch(/\[data-density="large"\]\s*\{\s*--control-h:\s*var\(--indie-control-height-large\)/);
    expect(indieTokens.control.height).toEqual({ compact: 24, regular: 28, large: 32 });
  });
  test("drawn heights in a row come only from --control-h", () => {
    for (const m of rowCss.matchAll(/(?:^|[;{\s])((?:min-)?(?:height|width)):\s*([^;}]+)/g)) {
      expect(`${m[1]}: ${m[2].trim()}`).toBe(`${m[1]}: var(--control-h)`);
    }
  });
});
