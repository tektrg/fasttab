import { useLayoutEffect, type RefObject } from "react";

/** Edge fade ("the fade IS the bar", skill indie-design references/edge-fades.md):
 *  a bar pinned at the edge floats OVER the full-height scroller, so the scroller
 *  pads itself by the bar's height. This publishes that height as `cssVar` on the
 *  bar's parent (the positioned container both live in) and keeps it current. */
export function useEdgeInset(bar: RefObject<HTMLElement | null>, cssVar: string, deps: readonly unknown[] = []) {
  useLayoutEffect(() => {
    const el = bar.current;
    const host = el?.parentElement;
    if (!el || !host) return;
    const sync = () => host.style.setProperty(cssVar, `${Math.round(el.getBoundingClientRect().height)}px`);
    sync();
    if (typeof ResizeObserver === "undefined") return () => host.style.removeProperty(cssVar);
    const ro = new ResizeObserver(sync);
    ro.observe(el);
    return () => {
      ro.disconnect();
      host.style.removeProperty(cssVar);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);
}
