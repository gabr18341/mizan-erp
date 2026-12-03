import { expect, test } from "@playwright/test";
import { clippedTables, cutBoxes, thinBoxes } from "./box-checks";

// R48: the width of a box in an editable table must not depend on the browser build. CI's Chrome 158 drew these
// boxes 24px narrower than Chrome 153 here (56–75 px) because the layout leaned on min-width on table cells, which
// CSS leaves undefined for cells. The variants below take that support away (and the web fonts, and the device
// scale) and the boxes must still be readable.
const P = "/design/inventory/stock";
const SCREENS = [`${P}/write-off-new`, `${P}/transfer-draft`, `${P}/transfer-new?error=1`, `${P}/opening`, `${P}/opening?state=errors`, `${P}/count-sheet`, `${P}/transfer-receive`];
const NO_CELL_MIN_WIDTH = ".mz-table td, .mz-table th { min-width: 0 !important; }";

const VARIANTS: { name: string; width: number; dsf?: number; cellMin?: boolean; noFonts?: boolean }[] = [
  { name: "1280", width: 1280 },
  { name: "1024", width: 1024 },
  { name: "1280, cells ignore min-width", width: 1280, cellMin: true },
  { name: "1024, cells ignore min-width", width: 1024, cellMin: true },
  { name: "1280, web fonts blocked", width: 1280, noFonts: true },
  { name: "1280, device scale 2", width: 1280, dsf: 2 },
];

for (const v of VARIANTS) {
  test.describe(`editable table boxes at ${v.name}`, () => {
    test.use({ viewport: { width: v.width, height: 900 }, deviceScaleFactor: v.dsf ?? 1 });
    for (const path of SCREENS) {
      test(path, async ({ page }) => {
        if (v.noFonts) await page.route(/\.(woff2?|ttf|otf)(\?|$)/, (r) => r.abort());
        await page.goto(path);
        await expect(page.locator(".mz-table--edit").first()).toBeVisible();
        if (v.cellMin) await page.addStyleTag({ content: NO_CELL_MIN_WIDTH });
        await page.evaluate(() => document.fonts.ready);
        expect(await clippedTables(page)).toEqual([]);
        expect(await thinBoxes(page)).toEqual([]);
        expect(await cutBoxes(page)).toEqual([]);
      });
    }
  });
}
