import { mkdirSync } from "node:fs";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { pickOption, selectField } from "./search-select";

// T003 Task 9a screenshots for review: the catalog screens from their /design previews (real components, fabricated data).
// Written to INVENTORY_SHOTS_DIR when set (the review folder), else to Playwright's output dir; never committed.
const DIR = process.env.INVENTORY_SHOTS_DIR ?? "test-results/screens-inventory";
const SIZES = { desktop: { width: 1280, height: 800 }, mobile: { width: 390, height: 844 } } as const;

const SCREENS: [string, string, (p: Page) => Locator][] = [
  ["01-items-list", "/design/inventory/items", (p) => p.getByRole("columnheader", { name: "متوسط التكلفة" })],
  ["02-item-form", "/design/inventory/item-form", (p) => p.getByRole("button", { name: "احفظ الصنف" })],
  ["03-item-form-usd", "/design/inventory/item-form?item=usd", (p) => p.getByTestId("sdg-price-حبة")],
  ["04-categories", "/design/inventory/categories", (p) => p.getByText("سكر وحلويات").first()],
  ["05-units", "/design/inventory/units", (p) => p.getByText("كرتونة").first()],
  ["06-price-lists", "/design/inventory/price-lists", (p) => p.getByRole("button", { name: "تحديث جماعي للأسعار" })],
  ["07-bulk-price-confirmation", "/design/inventory/price-lists?bulk=1", (p) => p.getByTestId("bulk-confirm")],
  ["08-import-preview-bad-row", "/design/inventory/import?state=bad", (p) => p.getByTestId("import-row-3")],
  ["09-import-success", "/design/inventory/import?state=done", (p) => p.getByTestId("import-done")],
  ["10-lookup-by-barcode", "/design/inventory/items?lookup=6221111111112", (p) => p.getByTestId("lookup-results")],
  ["12-labels-a4-sheet", "/design/inventory/labels?layout=a4-3x8", (p) => p.getByTestId("label-sheet")],
  ["13-labels-roll", "/design/inventory/labels?layout=roll-50x30", (p) => p.getByTestId("label-sheet")],
  ["14-bulk-uncertain", "/design/inventory/price-lists?bulk=uncertain", (p) => p.getByTestId("bulk-confirm")],
  ["15-import-file-control", "/design/inventory/import", (p) => p.getByTestId("import-file-name")],
  ["11-cashier-items-no-cost", "/design/inventory/items?as=cashier", (p) => p.getByRole("table")],
];

for (const [size, viewport] of Object.entries(SIZES)) {
  for (const [name, path, ready] of SCREENS) {
    test(`inventory screenshot ${name} ${size}`, async ({ page }) => {
      mkdirSync(DIR, { recursive: true });
      await page.setViewportSize(viewport);
      await page.goto(path);
      await expect(ready(page)).toBeVisible();
      await page.evaluate(() => document.fonts.ready);
      // A full-page capture stamps fixed/sticky chrome across the middle of the page: the bottom navigation is hidden and the sticky save
      // bar is laid out in the flow, so the picture shows the page as one long sheet. The dialog screens are captured as the viewport.
      const dialog = (await page.getByRole("dialog").count()) > 0;
      if (!dialog) {
        await page.addStyleTag({ content: '.mz-sticky-bar { position: static !important; } nav[aria-label="التنقل السفلي"] { display: none !important; }' });
      }
      await page.screenshot({ path: `${DIR}/${name}-${size}.png`, fullPage: !dialog });
    });
  }
}

// Fix round 2: the bulk-update guard after the dialog was closed and reopened.
for (const [size, viewport] of Object.entries(SIZES)) {
  test(`inventory screenshot 17-bulk-guard-reopened ${size}`, async ({ page }) => {
    mkdirSync(DIR, { recursive: true });
    await page.setViewportSize(viewport);
    await page.goto("/design/inventory/price-lists?bulk=uncertain");
    await clickHydrated(page.getByRole("dialog").getByRole("button", { name: "ألغِ" }).first());
    await page.getByRole("button", { name: "تحديث جماعي للأسعار" }).click();
    await expect(page.getByTestId("bulk-confirm")).toBeVisible();
    await expect(page.getByText("لم نتأكد من نتيجة تحديث سابق")).toBeVisible();
    await page.evaluate(() => document.fonts.ready);
    await page.screenshot({ path: `${DIR}/17-bulk-guard-reopened-${size}.png`, fullPage: false });
  });
}

// Fix round 3/4: the labels screen after a re-pricing that failed on the real request path (?live=1, the lookup answers 500): the branch
// is back on what the labels are priced for and the banner says so.
for (const [size, viewport] of Object.entries(SIZES)) {
  test(`inventory screenshot 18-labels-reprice-failed ${size}`, async ({ page }) => {
    mkdirSync(DIR, { recursive: true });
    await page.setViewportSize(viewport);
    await page.route("**/api/inventory/lookup**", (route) => route.fulfill({ status: 500, contentType: "text/html", body: "Internal Server Error" }));
    await page.goto("/design/inventory/labels?layout=a4-3x8&live=1");
    await pickOption(selectField(page.getByRole("main"), "الفرع"), "فرع الخرطوم");
    await expect(page.getByText("تعذّر تحديث الأسعار")).toBeVisible();
    await expect(page.getByTestId("label-priced-from")).toContainText("الفرع الرئيسي");
    await page.evaluate(() => document.fonts.ready);
    await page.addStyleTag({ content: 'nav[aria-label="التنقل السفلي"] { display: none !important; }' });
    await page.screenshot({ path: `${DIR}/18-labels-reprice-failed-${size}.png`, fullPage: true });
  });
}

// R2-4 on the real screen: a comma in a label count is refused with the Arabic field error, and 1,000 does not become 1 label.
test("labels: a comma in the count is refused with a field error and prints nothing", async ({ page }) => {
  await page.goto("/design/inventory/labels?layout=a4-3x8");
  const qty = page.getByLabel(/^عدد الملصقات — /).first();
  await qty.fill("1,000");
  await expect(page.getByText("بلا فاصلة").first()).toBeVisible();
  await qty.fill("١٬٠٠٠");
  await expect(page.getByText("بلا فاصلة")).toHaveCount(0);
  // R41a: «٢٬٥» and 1.5.2 are refused with the field error and print nothing for that row
  await qty.fill("٢٬٥");
  await expect(page.getByText("فاصل الآلاف «٬» يأتي كل ثلاث خانات").first()).toBeVisible();
  await qty.fill("1.5.2");
  await expect(page.getByText("اكتب رقماً فقط").first()).toBeVisible();
  await expect(qty).toHaveAttribute("aria-invalid", "true");
});
