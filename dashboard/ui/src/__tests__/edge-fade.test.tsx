/**
 * Edge fade guard ("the fade IS the bar"; skill indie-design
 * references/edge-fades.md). The owner had to explain this more than once, so
 * the wrong shapes fail here:
 *   - a bar with its own solid color (or a hairline) and a fade hung BELOW it;
 *   - a gradient that starts below the bar instead of at the screen edge;
 *   - a gradient that takes taps;
 *   - content that stops at the bar instead of scrolling underneath it.
 * Right shape: every top/bottom bar is pinned at the screen (or container)
 * edge, carries .indie-edge-fade-top/-bottom (transparent itself; its ::before
 * is the page-color gradient from that edge), and its controls sit on top.
 * Reference implementations: AptusFit GradientScrim.tsx / FloatingTabBar.tsx,
 * SpeechToDo desktop sidebar (styles.css "Sidebar Full-Height Scroll").
 */
import { afterEach, describe, expect, test } from "bun:test";
import { act } from "react";
import { createRoot } from "react-dom/client";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { Screen } from "../ui/Screen";

const src = (p: string) => readFileSync(join(import.meta.dir, "..", p), "utf8");
const rules = (css: string) =>
  [...css.replace(/\/\*[\s\S]*?\*\//g, "").matchAll(/([^{}]+)\{([^{}]*)\}/g)].map((m) => ({
    sels: m[1].trim().split(",").map((s) => s.trim().replace(/\s+/g, " ")),
    decls: Object.fromEntries(
      m[2].split(";").map((d) => d.split(/:(.*)/s).map((x) => x?.trim() ?? "")).filter(([k, v]) => k && v),
    ) as Record<string, string>,
  }));

const APP_CSS = ["index.css", "components/phone/phone.css", "ui/Screen.css"];
const allRules = APP_CSS.flatMap((f) => rules(src(f)).map((r) => ({ ...r, file: f })));

/** Every bar in Agent Bar web: where it is rendered, its CSS selector, the edge it is pinned to. */
const BARS = [
  { name: "desktop header", file: "App.tsx", tag: /<header className="indie-edge-fade-top">/g, count: 2, sel: "header", edge: "top" },
  { name: "phone header", file: "components/phone/PhoneShell.tsx", tag: /<header className="indie-edge-fade-top">/g, count: 1, sel: "header", edge: "top" },
  { name: "phone tab bar", file: "components/phone/TabBar.tsx", tag: /className="phone-tabbar indie-edge-fade-bottom"/g, count: 1, sel: ".phone-tabbar", edge: "bottom" },
  { name: "screen head", file: "ui/Screen.tsx", tag: /className="ui-screen__head indie-edge-fade-top"/g, count: 1, sel: ".ui-screen__head", edge: "top" },
  { name: "screen footer", file: "ui/Screen.tsx", tag: /className="ui-screen__footer indie-edge-fade-bottom"/g, count: 1, sel: ".ui-screen__footer", edge: "bottom" },
  { name: "panel composer", file: "components/RowMessages.tsx", tag: /className="rp-composerband indie-edge-fade-bottom"/g, count: 1, sel: ".rp-composerband", edge: "bottom" },
] as const;

/** Rules that style the bar box itself (not its children or ::before). */
const barRules = (sel: string) =>
  allRules.filter((r) => r.sels.some((s) => s === sel || s === `${sel}.indie-edge-fade-top` || s === `${sel}.indie-edge-fade-bottom` || s.endsWith(` ${sel}`) || /\[[^\]]+\]$/.test(s) && s.replace(/\[[^\]]+\]$/, "").endsWith(sel)));

const SURFACE_PROPS = ["background", "background-color", "border", "border-top", "border-bottom", "box-shadow", "backdrop-filter", "-webkit-backdrop-filter"];
const isNothing = (v: string) => /^(none|transparent|0|0px)$/.test(v);

describe("edge fade: the fade IS the bar", () => {
  test.each(BARS.map((b) => [b.name, b] as const))("%s carries the shared edge-fade class", (_n, b) => {
    expect(src(b.file).match(b.tag)?.length ?? 0).toBe(b.count);
  });

  test.each(BARS.map((b) => [b.name, b] as const))("%s has no color, hairline or blur of its own (controls float on the gradient)", (_n, b) => {
    const bad = barRules(b.sel).flatMap((r) =>
      SURFACE_PROPS.filter((p) => r.decls[p] && !isNothing(r.decls[p])).map((p) => `${r.file}: ${r.sels.join(", ")} { ${p}: ${r.decls[p]} }`),
    );
    expect(bad).toEqual([]);
  });

  test.each(BARS.map((b) => [b.name, b] as const))("%s is pinned AT the screen/container edge (the gradient starts there)", (_n, b) => {
    const decls = Object.assign({}, ...barRules(b.sel).filter((r) => !r.sels.some((s) => s.includes("data-keyboard"))).map((r) => r.decls));
    expect(["sticky", "fixed", "absolute"]).toContain(decls.position);
    expect(decls[b.edge]).toBe("0");
  });

  test("content scrolls under the bars and clears them at rest (padding = bar + tail)", () => {
    const css = APP_CSS.map(src).join("\n");
    expect(css).toMatch(/header\.indie-edge-fade-top\s*\{[^}]*margin-bottom:\s*var\(--indie-edge-fade-top-tail\)/);
    expect(css).toMatch(/\.phone-app\s*\{[^}]*calc\(var\(--ui-tabbar-height\) \+ env\(safe-area-inset-bottom, 0px\) \+ var\(--indie-edge-fade-bottom-tail\)\)/);
    expect(css).toMatch(/--ui-screen-body-top:\s*calc\(var\(--ui-screen-head-h[^;]*\+ var\(--indie-edge-fade-top-tail\)\)/);
    expect(css).toMatch(/--ui-screen-body-bottom:\s*calc\(var\(--ui-screen-foot-h[^;]*\+ var\(--indie-edge-fade-bottom-tail\)\)/);
    expect(css).toMatch(/\.rp-msglog\s*\{[^}]*padding:[^;]*var\(--rp-composer-h[^;]*\+ var\(--indie-edge-fade-bottom-tail\)/);
  });

  test("the v1 shapes are gone (solid bar + fade below it, content masks)", () => {
    const everything = [...APP_CSS, "App.tsx", "components/phone/PhoneShell.tsx", "components/phone/AgentsTab.tsx", "components/phone/TabBar.tsx", "ui/Screen.tsx", "components/RowMessages.tsx"].map(src).join("\n");
    expect(everything).not.toMatch(/indie-edge-fade-(backdrop|mask)|--indie-edge-fade-(top|bottom)-length/);
    // Nothing else hangs a fade under a bar.
    expect(everything).not.toMatch(/::after\s*\{[^}]*top:\s*100%/);
  });

  test("the installed @tektrg/design-tokens is v2 (gradient from the edge, never takes taps)", () => {
    const tokens = readFileSync(join(import.meta.dir, "..", "..", "node_modules", "@tektrg", "design-tokens", "dist", "tokens.css"), "utf8");
    const before = (edge: string) => [...tokens.matchAll(new RegExp(`\\n\\.indie-edge-fade-${edge}::before \\{([^}]*)\\}`, "g"))].map((m) => m[1]).join("");
    expect(before("top")).toMatch(/top: 0;/);
    expect(before("bottom")).toMatch(/bottom: 0;/);
    expect(tokens).toMatch(/\.indie-edge-fade-bottom::before,\s*\.indie-edge-fade-layer-top,\s*\.indie-edge-fade-layer-bottom \{[^}]*pointer-events: none;/);
    expect(tokens).toMatch(/\.indie-edge-fade-top,\s*\.indie-edge-fade-bottom \{[^}]*background: transparent;[^}]*border: 0;/);
  });
});

describe("Screen publishes its bar heights so the body clears them", () => {
  const unmounts: Array<() => void> = [];
  afterEach(() => {
    while (unmounts.length) unmounts.pop()!();
    document.body.innerHTML = "";
  });

  test("head and footer heights land on .ui-screen; data-footer switches the bottom inset", () => {
    const host = document.createElement("div");
    document.body.appendChild(host);
    const root = createRoot(host);
    act(() => root.render(<Screen open onClose={() => {}} title="T" footer={<button type="button">Send</button>}>body</Screen>));
    unmounts.push(() => act(() => root.unmount()));
    const screen = document.querySelector(".ui-screen") as HTMLElement;
    expect(screen.hasAttribute("data-footer")).toBe(true);
    expect(screen.style.getPropertyValue("--ui-screen-head-h")).toMatch(/^\d+px$/);
    expect(screen.style.getPropertyValue("--ui-screen-foot-h")).toMatch(/^\d+px$/);
  });
});
