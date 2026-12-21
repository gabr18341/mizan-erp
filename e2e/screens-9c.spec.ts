import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { cutBoxes } from "./box-checks";
import { pdfStats } from "./pdf-stats";
import { pickOption, selectField } from "./search-select";

// T003 Task 9c screenshots for review: the reports, the inventory settings, the unit form's switch and a limited member's new transfer,
// from their /design previews (real components, fabricated data). Written to SHOTS_9C_DIR when set (the review folder), else to
// Playwright's output dir; never committed. The print previews are rendered from the PDF Chrome prints (page.pdf), not from the screen.
const DIR = process.env.SHOTS_9C_DIR ?? "test-results/screens-9c";
const SIZES = { desktop: { width: 1280, height: 800 }, mobile: { width: 390, height: 844 } } as const;
const R = "/design/inventory/reports";
const KINDS = ["balances", "valuation", "item-card", "low-stock", "expiry", "negative-stock", "in-transit", "slow-moving", "count-differences", "write-offs"] as const;
const TITLE: Record<(typeof KINDS)[number], string> = {
  balances: "أرصدة المخزون", valuation: "تقييم المخزون بالتكلفة", "item-card": "بطاقة الصنف", "low-stock": "الأصناف تحت الحد الأدنى", expiry: "الصلاحية",
  "negative-stock": "الأرصدة السالبة", "in-transit": "بضاعة في الطريق", "slow-moving": "الأصناف الراكدة", "count-differences": "فروقات الجرد", "write-offs": "الإتلاف",
};
const h1 = (name: string) => (p: Page) => p.getByRole("heading", { level: 1, name, exact: true });

type Shot = [string, string, (p: Page) => Locator, ((p: Page) => Promise<void>)?];
const SHOTS: Shot[] = [
  ["01-reports-hub-owner", R, h1("تقارير المخزون")],
  ["02-reports-hub-no-cost", `${R}?as=store`, h1("تقارير المخزون")],
  ...KINDS.map((k, i): Shot => [`${String(3 + i).padStart(2, "0")}-${k}`, `${R}/${k}`, h1(TITLE[k])]),
  ...KINDS.map((k, i): Shot => [`${String(13 + i)}-${k}-empty`, `${R}/${k}?state=empty`, h1(TITLE[k])]),
  ...KINDS.map((k, i): Shot => [`${String(23 + i)}-${k}-no-cost-member`, `${R}/${k}?as=store`, h1(k === "valuation" ? "تقييم المخزون" : TITLE[k])]),
  ...KINDS.map((k, i): Shot => [`${String(33 + i)}-${k}-capped`, `${R}/${k}?state=capped`, h1(TITLE[k])]),
  ["43-item-card-needs-item", `${R}/item-card?state=needItem`, (p) => p.getByText("اكتب رمز صنف ثم اضغط «اعرض» لعرض بطاقته.", { exact: true })],
  ["44-report-loading", `${R}/balances?state=loading`, (p) => p.getByRole("status").filter({ hasText: "يجري تحميل التقرير…" })],
  ["45-report-filter-error", `${R}/expiry?days=-3`, (p) => p.getByText("قيمة غير صالحة — صحّحها أو امسحها", { exact: true })],
  ["46-settings-owner", "/design/settings/inventory", h1("إعدادات المخزون")],
  ["47-settings-non-owner", "/design/settings/inventory?as=store", h1("إعدادات المخزون")],
  ["48-unit-form-fractions", "/design/inventory/units", (p) => p.getByRole("switch", { name: "تقبل الكسور" }),
    async (p) => { await p.getByRole("button", { name: "عدّل كيلو", exact: true }).click(); }],
  ["49-limited-member-new-transfer-destinations", "/design/inventory/stock/transfer-new?as=store", (p) => p.getByRole("combobox", { name: "إلى مخزن" }),
    async (p) => { await pickOption(selectField(p, "إلى مخزن"), "المخزن الرئيسي", "المخزن الرئيسي — الفرع الرئيسي"); }],
];

for (const [size, viewport] of Object.entries(SIZES)) {
  for (const [name, path, ready, prepare] of SHOTS) {
    test(`9c screenshot ${name} ${size}`, async ({ page }) => {
      mkdirSync(DIR, { recursive: true });
      await page.setViewportSize(viewport);
      await page.goto(path);
      if (prepare) await prepare(page);
      await expect(ready(page)).toBeVisible();
      await page.evaluate(() => document.fonts.ready);
      const dialog = (await page.getByRole("dialog").count()) > 0;
      if (!dialog) await page.addStyleTag({ content: 'nav[aria-label="التنقل السفلي"] { display: none !important; }' });
      expect(await cutBoxes(page)).toEqual([]);
      if (size === "mobile" && !dialog) {
        const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
        expect(wide).toBeLessThanOrEqual(1);
      }
      await page.screenshot({ path: `${DIR}/${name}-${size}.png`, fullPage: !dialog });
    });
  }
}

// the print preview: Chrome's own PDF of the page (print media, the report's @page A4 landscape), page 1 rendered to PNG
for (const [n, kind] of [["50", "write-offs"], ["51", "balances"]] as const) {
  test(`9c print preview ${n}-${kind} (from the PDF)`, async ({ page }) => {
    mkdirSync(DIR, { recursive: true });
    await page.goto(`${R}/${kind}`);
    await expect(page.getByRole("button", { name: "اطبع" })).toBeVisible();
    await expect(page.locator("html")).toHaveClass(/(^|\s)mz-print-report(\s|$)/);
    await page.evaluate(() => document.fonts.ready);
    const pdf = await page.pdf({ preferCSSPageSize: true, printBackground: true });
    const file = `${DIR}/${n}-${kind}-print.pdf`;
    writeFileSync(file, pdf);
    // what runs everywhere (CI has no poppler): pages exist, every page is A4 landscape (842 x 595 pt), text is drawn on them,
    // and in print media the report's title and table are visible while the filter form is not
    const stats = pdfStats(pdf);
    expect(stats.pages).toBeGreaterThan(0);
    expect(stats.sizes.length).toBeGreaterThan(0);
    for (const [w, h] of stats.sizes) { expect(Math.abs(w - 841.89)).toBeLessThan(2); expect(Math.abs(h - 595.28)).toBeLessThan(2); }
    expect(stats.text).toBeGreaterThan(20);
    await page.emulateMedia({ media: "print" });
    // the printed head (unified printing, PrintReportHeader): the company's letterhead, the report's title and its scope with the printed-at time
    await expect(page.getByText("شركة النيل للتجارة المحدودة", { exact: true }).filter({ visible: true })).toBeVisible();
    await expect(page.getByText(TITLE[kind], { exact: true }).filter({ visible: true }).first()).toBeVisible();
    await expect(page.getByText("تاريخ الطباعة", { exact: true }).filter({ visible: true })).toBeVisible();
    await expect(page.getByRole("table").first()).toBeVisible();
    await expect(page.getByRole("button", { name: "اعرض" })).toBeHidden();
    await page.emulateMedia({ media: "screen" });
    // the PNG of page 1 is for the human review only, made where the tool exists
    if (spawnSync("pdftoppm", ["-v"]).error === undefined)
      execFileSync("pdftoppm", ["-png", "-r", "110", "-f", "1", "-l", "1", "-singlefile", file, `${DIR}/${n}-${kind}-print-desktop`]);
  });
}
