import { expect, test } from "@playwright/test";
import { clippedTables, cutBoxes, thinBoxes } from "./box-checks";

// R48: the width of a box in an editable table must not depend on the browser build or on spare table width.
// CI's Chrome 158 drew these boxes 24px narrower than Chrome 153 here (56–75 px); the cause could not be reproduced,
// so every box carries its own floor with a 32px margin, and the grid turns into cards where those floors do not fit.
const P = "/design/inventory/stock";

/** Each editable screen and the narrowest viewport at which it is a grid (below it: cards). */
const SCREENS: { path: string; gridFrom: number }[] = [
  { path: `${P}/write-off-new`, gridFrom: 1200 },
  { path: `${P}/write-off-draft`, gridFrom: 1200 },
  { path: `${P}/transfer-draft`, gridFrom: 1200 },
  { path: `${P}/transfer-new?error=1`, gridFrom: 1200 },
  { path: `${P}/opening`, gridFrom: 1360 },
  { path: `${P}/opening?state=errors`, gridFrom: 1360 },
  { path: `${P}/count-sheet`, gridFrom: 1024 },
  { path: `${P}/transfer-receive`, gridFrom: 1024 },
];
const NO_CELL_MIN_WIDTH = ".mz-table td, .mz-table th { min-width: 0 !important; }";
/** No spare width to lean on: the table shrinks to the sum of its columns' floors. */
const TABLE_AT_MINIMUM = ".mz-table--edit { width: 1px !important; }";
/** Native controls drawn wider than here (the reviewer's best guess for CI): every box loses 32px of room. */
const CONTROLS_32_WIDER = ".mz-table--edit input:not([type=checkbox]):not([type=file]), .mz-table--edit select { padding-inline-end: 44px !important; }";

type Variant = { name: string; width?: number; atGridFrom?: boolean; dsf?: number; css?: string[]; noFonts?: boolean };
const VARIANTS: Variant[] = [
  { name: "1280", width: 1280 },
  { name: "1200", width: 1200 },
  { name: "1024", width: 1024 },
  { name: "1280, cells ignore min-width", width: 1280, css: [NO_CELL_MIN_WIDTH] },
  { name: "1280, web fonts blocked", width: 1280, noFonts: true },
  { name: "1280, device scale 2", width: 1280, dsf: 2 },
  { name: "narrowest grid width, table at its minimum", atGridFrom: true, css: [TABLE_AT_MINIMUM] },
  { name: "narrowest grid width, table at its minimum, controls 32px wider", atGridFrom: true, css: [TABLE_AT_MINIMUM, CONTROLS_32_WIDER] },
  { name: "narrowest grid width, table at its minimum, controls 32px wider, fonts blocked", atGridFrom: true, css: [TABLE_AT_MINIMUM, CONTROLS_32_WIDER], noFonts: true },
  { name: "1360", width: 1360 },
];

for (const v of VARIANTS) {
  test.describe(`editable table boxes at ${v.name}`, () => {
    for (const s of SCREENS) {
      const width = v.atGridFrom ? s.gridFrom : v.width!;
      test(s.path, async ({ browser }) => {
        const context = await browser.newContext({ viewport: { width, height: 900 }, deviceScaleFactor: v.dsf ?? 1 });
        const page = await context.newPage();
        if (v.noFonts) await page.route(/\.(woff2?|ttf|otf)(\?|$)/, (r) => r.abort());
        await page.goto(s.path);
        await expect(page.locator(".mz-table--edit").first()).toBeVisible();
        for (const css of v.css ?? []) await page.addStyleTag({ content: css });
        await page.evaluate(() => document.fonts.ready);
        // a grid from its breakpoint up, cards below it (m-d: short tables stay a grid from 1024)
        const display = await page.locator(".mz-table--edit").first().evaluate((t) => getComputedStyle(t).display);
        expect(display).toBe(width >= s.gridFrom ? "table" : "block");
        expect(await clippedTables(page)).toEqual([]);
        expect(await thinBoxes(page)).toEqual([]);
        expect(await cutBoxes(page)).toEqual([]);
        await context.close();
      });
    }
  });
}
