import { expect, test } from "@playwright/test";
import { mkdirSync } from "node:fs";

const DIR = process.env.INVENTORY_SHOTS_DIR ?? "test-results/screens-components";

test.describe("shared components gallery (design preview)", () => {
  test("a permission-hidden column is absent from the DOM, and the dialogs open and close", async ({ page }) => {
    await page.goto("/design/components");
    await expect(page.getByRole("heading", { name: "المكونات المشتركة" })).toBeVisible();
    const table = page.getByRole("table");
    await expect(table.getByRole("columnheader", { name: "متوسط التكلفة" })).toBeVisible();
    await page.getByLabel("أظهر عمود التكلفة (صلاحية)").uncheck();
    await expect(table.getByRole("columnheader", { name: "متوسط التكلفة" })).toHaveCount(0);
    await expect(page.locator("table").getByText("1,180.5")).toHaveCount(0);

    await page.getByRole("button", { name: "موافقة المدير" }).click();
    const dlg = page.getByRole("dialog");
    await expect(dlg.getByLabel("الرمز السري")).toHaveAttribute("type", "password");
    await dlg.getByRole("button", { name: "إلغاء" }).last().click();
    await expect(dlg).toHaveCount(0);
  });

  test("390px: no horizontal overflow", async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto("/design/components");
    await expect(page.getByRole("heading", { name: "المكونات المشتركة" })).toBeVisible();
    const over = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    expect(over).toBeLessThanOrEqual(0);
  });

  for (const [size, viewport] of [["desktop", { width: 1280, height: 900 }], ["mobile", { width: 390, height: 844 }]] as const) {
    test(`screenshot: shared components ${size}`, async ({ page }) => {
      mkdirSync(DIR, { recursive: true });
      await page.setViewportSize(viewport);
      await page.goto("/design/components");
      await expect(page.getByRole("heading", { name: "المكونات المشتركة" })).toBeVisible();
      await page.evaluate(() => document.fonts.ready);
      await page.addStyleTag({ content: 'nav[aria-label="التنقل السفلي"] { display: none !important; }' });
      await page.screenshot({ path: `${DIR}/16-shared-components-${size}.png`, fullPage: true });
    });
  }
});
