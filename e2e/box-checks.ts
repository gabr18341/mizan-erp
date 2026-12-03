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

/**
 * The smallest margin of any visible box in an editable table, in px: room minus «1500.5» for every box, and room minus the
 * shown text (a select's chosen option, an empty box's placeholder). Negative means cut or squeezed.
 */
export function boxSlack(page: Page): Promise<{ slack: number; where: string }> {
  return page.evaluate(() => {
    const ctx = document.createElement("canvas").getContext("2d")!;
    let best = { slack: Number.POSITIVE_INFINITY, where: "" };
    for (const e of document.querySelectorAll<HTMLInputElement | HTMLSelectElement>(".mz-table--edit input:not([type=checkbox]):not([type=file]):not([type=date]), .mz-table--edit select")) {
      if (e.offsetParent === null) continue;
      const cs = getComputedStyle(e);
      ctx.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
      const isSelect = e instanceof HTMLSelectElement;
      const room = e.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight) - (isSelect ? 24 : 0);
      const shown = isSelect ? (e.selectedOptions[0]?.text ?? "") : (e.value ? "" : e.placeholder);
      const need = Math.max(ctx.measureText("1500.5").width, shown ? ctx.measureText(shown).width : 0);
      const slack = Math.floor(room - need);
      if (slack < best.slack) best = { slack, where: e.labels?.[0]?.textContent ?? e.getAttribute("aria-label") ?? shown };
    }
    return best;
  });
}

/** Spare width of the editable grids: the wrapper's width minus the table's own minimum width (smallest over the grids shown). */
export function tableSpare(page: Page): Promise<number | null> {
  return page.evaluate(() => {
    let spare: number | null = null;
    for (const t of document.querySelectorAll<HTMLTableElement>(".mz-table--edit")) {
      if (getComputedStyle(t).display !== "table") continue;
      const before = t.style.getPropertyValue("width");
      t.style.setProperty("width", "1px", "important");
      const min = t.offsetWidth;
      t.style.removeProperty("width");
      if (before) t.style.setProperty("width", before);
      const s = t.parentElement!.clientWidth - min;
      spare = spare === null ? s : Math.min(spare, s);
    }
    return spare;
  });
}
