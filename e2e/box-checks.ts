import type { Page } from "@playwright/test";

// Readability of the boxes in editable tables (T003 9b, R48): measured in each box's own font, so the check does not
// depend on which browser build or font fallback draws the page.

/** Selects whose chosen option, and empty boxes whose placeholder, do not fit their box. */
export function cutBoxes(page: Page): Promise<string[]> {
  return page.evaluate(() => {
    const ctx = document.createElement("canvas").getContext("2d")!;
    return [...document.querySelectorAll<HTMLSelectElement | HTMLInputElement>(".mz-table--edit select, .mz-table--edit input[placeholder]")].filter((e) => e.offsetParent !== null).flatMap((s) => {
      const cs = getComputedStyle(s);
      ctx.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
      const isSelect = s instanceof HTMLSelectElement;
      // a select shows its chosen option; an empty box shows its placeholder («يوم/شهر/سنة» must not lose its first word)
      const text = isSelect ? (s.selectedOptions[0]?.text ?? "") : (s.value ? "" : s.placeholder);
      // the native arrow (appearance: auto) sits inside the box but outside the padding: keep 24px for it
      const room = s.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight) - (isSelect ? 24 : 0);
      return ctx.measureText(text).width > room ? [text] : [];
    });
  });
}

/** Boxes too narrow to show «1500.5», the example our own number hint gives (the native date helper is excluded). */
export function thinBoxes(page: Page): Promise<string[]> {
  return page.evaluate(() => {
    const ctx = document.createElement("canvas").getContext("2d")!;
    return [...document.querySelectorAll<HTMLInputElement | HTMLSelectElement>(".mz-table--edit input:not([type=checkbox]):not([type=file]):not([type=date]), .mz-table--edit select")]
      .filter((e) => e.offsetParent !== null).flatMap((e) => {
        const cs = getComputedStyle(e);
        ctx.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
        const room = e.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight) - (e.tagName === "SELECT" ? 24 : 0);
        return ctx.measureText("1500.5").width > room ? [`${e.labels?.[0]?.textContent ?? e.getAttribute("aria-label")} ${e.clientWidth}`] : [];
      });
  });
}

/** An editable table hidden behind a sideways scroll (how much it overflows its wrapper). */
export function clippedTables(page: Page): Promise<number[]> {
  return page.evaluate(() => [...document.querySelectorAll(".mz-table--edit")].map((t) => t.parentElement!.scrollWidth - t.parentElement!.clientWidth).filter((d) => d > 1));
}
