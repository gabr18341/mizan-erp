import { inflateSync } from "node:zlib";
import { mkdirSync, writeFileSync } from "node:fs";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";

// C3-1: what actually comes out of the printer. Print media is emulated for the DOM checks and page.pdf() (Chrome's own print
// pipeline) gives the pages: their count, their size and what is drawn on them. The PDFs are kept under test-results for review.
const DIR = process.env.PRINT_OUT_DIR ?? "test-results/print";
const MM = 72 / 25.4;

/** Page count, page sizes (pt) and the drawing operators of a PDF Chrome wrote (content streams are Flate-compressed). */
function pdfStats(pdf: Buffer) {
  const s = pdf.toString("latin1");
  const pages = (s.match(/\/Type\s*\/Page(?![s\w])/g) ?? []).length;
  const sizes = [...s.matchAll(/\/MediaBox\s*\[\s*0 0 ([\d.]+) ([\d.]+)\s*\]/g)].map((m) => [Number(m[1]), Number(m[2])] as const);
  let text = 0;
  let fills = 0;
  const rx = /stream\r?\n/g;
  let m: RegExpExecArray | null;
  while ((m = rx.exec(s))) {
    const start = m.index + m[0].length;
    const end = s.indexOf("endstream", start);
    try {
      const body = inflateSync(pdf.subarray(start, end)).toString("latin1");
      text += (body.match(/\bT[jJ]\b/g) ?? []).length;
      fills += (body.match(/\b(f\*?|re)\b/g) ?? []).length;
    } catch { /* not a compressed content stream (fonts, images) */ }
  }
  return { pages, sizes, text, fills };
}

/** Text that is visible in the current media, inside and outside the label sheet. */
const visibleText = (page: Page) =>
  page.evaluate(() => {
    const inSheet: string[] = [];
    const outside: string[] = [];
    const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walk.nextNode()) {
      const node = walk.currentNode;
      const text = node.textContent?.trim();
      const el = node.parentElement;
      if (!text || !el || !el.checkVisibility({ visibilityProperty: true, opacityProperty: false })) continue;
      const r = el.getBoundingClientRect();
      if (r.width === 0 && r.height === 0) continue;
      (el.closest(".mz-label-sheet") ? inSheet : outside).push(text);
    }
    return { inSheet, outside };
  });

/** Dark pixels in a full-page capture of the print rendering, counted in the browser (no image library needed). */
async function darkPixels(page: Page): Promise<number> {
  const png = (await page.screenshot({ fullPage: true })).toString("base64");
  return page.evaluate(async (b64) => {
    const img = new Image();
    img.src = `data:image/png;base64,${b64}`;
    await img.decode();
    const c = document.createElement("canvas");
    c.width = img.width;
    c.height = img.height;
    const ctx = c.getContext("2d")!;
    ctx.drawImage(img, 0, 0);
    const d = ctx.getImageData(0, 0, c.width, c.height).data;
    let n = 0;
    for (let i = 0; i < d.length; i += 4) if (d[i] < 100 && d[i + 1] < 100 && d[i + 2] < 100) n++;
    return n;
  }, png);
}

test.describe("printing", () => {
  for (const { layout, size, pages, perPage } of [
    { layout: "a4-3x8", size: [210, 297], pages: 1, perPage: 5 },
    { layout: "roll-50x30", size: [50, 30], pages: 5, perPage: 1 },
  ]) {
    test(`labels ${layout}: the printed pages carry the labels and nothing else`, async ({ page }) => {
      await page.goto(`/design/inventory/labels?layout=${layout}`);
      const sheet = page.getByTestId("label-sheet");
      await expect(sheet).toHaveAttribute("data-pages", String(pages));
      await expect(page.locator("html")).toHaveClass(/(^|\s)mz-print-labels(\s|$)/);
      await page.evaluate(() => document.fonts.ready);

      await page.emulateMedia({ media: "print" });
      const { inSheet, outside } = await visibleText(page);
      expect(outside, "app chrome, form and banners are not printed").toEqual([]);
      expect(inSheet).toEqual(expect.arrayContaining(["سكر الأمل 1 كيلو"]));
      expect(inSheet.length).toBeGreaterThanOrEqual(5 * 3); // name, unit and code of every label
      await expect(page.getByTestId("label").first()).toBeVisible();
      // the sheet starts at the page's corner
      const box = await sheet.evaluate((el) => { const r = el.getBoundingClientRect(); return { x: r.left + scrollX, y: r.top + scrollY }; });
      expect(Math.abs(box.y)).toBeLessThan(1);
      expect(await darkPixels(page)).toBeGreaterThan(2000);

      const pdf = await page.pdf({ preferCSSPageSize: true, printBackground: true });
      mkdirSync(DIR, { recursive: true });
      writeFileSync(`${DIR}/labels-${layout}.pdf`, pdf);
      const st = pdfStats(pdf);
      expect(st.pages, "one printed page per sheet page, no blank page after").toBe(pages);
      for (const [w, h] of st.sizes) {
        expect(Math.abs(w - size[0] * MM)).toBeLessThan(1.5);
        expect(Math.abs(h - size[1] * MM)).toBeLessThan(1.5);
      }
      expect(st.text, "label text is drawn").toBeGreaterThanOrEqual(pages * perPage * 3);
      expect(st.fills, "bars are drawn").toBeGreaterThanOrEqual(pages * perPage);
    });
  }

  test("labels: a sheet that runs onto a second page prints two pages", async ({ page }) => {
    await page.goto("/design/inventory/labels?layout=a4-3x8");
    await page.getByLabel("ملصقات مستعملة في أول ورقة").fill("22");
    await expect(page.getByTestId("label-sheet")).toHaveAttribute("data-pages", "2");
    await page.emulateMedia({ media: "print" });
    expect(pdfStats(await page.pdf({ preferCSSPageSize: true })).pages).toBe(2);
  });

  test("trial balance: the report prints as before (content, totals line, no label print rules)", async ({ page }) => {
    await page.goto("/design/trial-balance");
    await expect(page.locator("tfoot").first()).toBeVisible();
    await expect(page.locator("html")).not.toHaveClass(/mz-print-labels/);
    await page.emulateMedia({ media: "print" });
    const { outside } = await visibleText(page);
    expect(outside.length).toBeGreaterThan(30);
    const foot = page.locator("tfoot td").last();
    await expect(foot).toBeVisible();
    const style = await foot.evaluate((el) => { const s = getComputedStyle(el); return { w: s.borderTopWidth, style: s.borderTopStyle, visibility: s.visibility }; });
    expect(style).toEqual({ w: "1px", style: "solid", visibility: "visible" });
    await expect(page.getByRole("navigation").first()).toBeHidden(); // the shell is not printed (main's rule)
    const st = pdfStats(await page.pdf({ printBackground: true }));
    expect(st.pages).toBeGreaterThanOrEqual(1);
    expect(st.text).toBeGreaterThan(100);
  });

  // I4-1: Next keeps a visited page alive but hidden (cacheComponents / Activity). Nothing the labels page added to the document may
  // survive that: a report printed after it must come out exactly as on a fresh load.
  const pageRules = (page: Page) =>
    page.evaluate(() => {
      let n = 0;
      for (const sheet of Array.from(document.styleSheets)) {
        try { for (const r of Array.from(sheet.cssRules)) n += countPage(r); } catch { /* cross-origin sheet */ }
      }
      return n;
      function countPage(r: CSSRule): number {
        if (r instanceof CSSPageRule) return 1;
        const inner = (r as CSSGroupingRule).cssRules;
        return inner ? Array.from(inner).reduce((a, x) => a + countPage(x), 0) : 0;
      }
    });
  const clientNav = (page: Page, href: string) => page.evaluate((h) => (window as unknown as { next: { router: { push: (u: string) => void } } }).next.router.push(h), href);

  for (const layout of ["roll-50x30", "a4-3x8"]) {
    test(`after the labels page (${layout}), a client navigation to the trial balance prints like a fresh load; Back still prints labels`, async ({ page }) => {
      await page.goto("/design/trial-balance");
      await expect(page.locator("tfoot").first()).toBeVisible();
      await page.emulateMedia({ media: "print" });
      const fresh = pdfStats(await page.pdf({ preferCSSPageSize: true }));
      const freshRules = await pageRules(page);
      await page.emulateMedia({ media: "screen" });

      await page.goto(`/design/inventory/labels?layout=${layout}`);
      await expect(page.getByTestId("label-sheet")).toBeVisible();
      expect(await pageRules(page)).toBe(freshRules + 1);
      await clientNav(page, "/design/trial-balance");
      await expect(page).toHaveURL(/\/design\/trial-balance$/);
      await expect(page.locator("tfoot:visible").first()).toBeVisible();
      await expect(page.locator("html")).not.toHaveClass(/mz-print-labels/);
      expect(await pageRules(page), "no @page rule of the labels page is left").toBe(freshRules);
      await page.emulateMedia({ media: "print" });
      const pdf = await page.pdf({ preferCSSPageSize: true });
      mkdirSync(DIR, { recursive: true });
      writeFileSync(`${DIR}/trial-balance-after-labels-${layout}.pdf`, pdf);
      const after = pdfStats(pdf);
      expect(after.pages).toBe(fresh.pages);
      expect(after.sizes).toEqual(fresh.sizes);
      await page.emulateMedia({ media: "screen" });

      await page.goBack();
      await expect(page.getByTestId("label-sheet")).toBeVisible();
      await expect(page.locator("html")).toHaveClass(/mz-print-labels/);
      await page.emulateMedia({ media: "print" });
      const back = pdfStats(await page.pdf({ preferCSSPageSize: true }));
      expect(back.pages).toBe(layout === "a4-3x8" ? 1 : 5);
      const [w] = back.sizes[0];
      expect(Math.abs(w - (layout === "a4-3x8" ? 210 : 50) * MM)).toBeLessThan(1.5);
    });
  }

  test("switching the layout keeps exactly one @page rule, the chosen one", async ({ page }) => {
    await page.goto("/design/inventory/labels?layout=a4-3x8");
    await expect(page.getByTestId("label-sheet")).toBeVisible();
    const base = await pageRules(page);
    await page.getByLabel("المقاس").selectOption("roll-50x30");
    await page.getByLabel("المقاس").selectOption("roll-40x25");
    await expect(page.getByTestId("label-sheet")).toHaveAttribute("data-layout", "roll-40x25");
    expect(await pageRules(page)).toBe(base);
    await page.emulateMedia({ media: "print" });
    const st = pdfStats(await page.pdf({ preferCSSPageSize: true }));
    expect(Math.abs(st.sizes[0][0] - 40 * MM)).toBeLessThan(1.5);
    expect(Math.abs(st.sizes[0][1] - 25 * MM)).toBeLessThan(1.5);
  });
});
