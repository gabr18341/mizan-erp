import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";

// T003 9a fix round 4: a request that never answers (m3-5, m3-6) and the labels re-pricing failure on the real path (m3-8).

/** Server actions are POSTs carrying a Next-Action header: hold them for ever, as a dead connection would. */
async function hangServerActions(page: Page) {
  await page.route("**/*", (route) => {
    const req = route.request();
    if (req.method() === "POST" && req.headers()["next-action"]) return; // never fulfilled
    return route.fallback();
  });
}

test.describe("a request that never answers", () => {
  test("gallery: a pending dialog says there is no answer yet after a minute and can then be closed", async ({ page }) => {
    await page.clock.install();
    await page.goto("/design/components");
    await page.getByRole("button", { name: "نافذة قيد الحفظ" }).click();
    const dlg = page.getByRole("dialog");
    await page.keyboard.press("Escape");
    await page.keyboard.press("Escape");
    await expect(dlg).toBeVisible();
    await expect(dlg.getByText("لم يصل رد بعد")).toHaveCount(0);
    await page.clock.fastForward("01:01");
    await expect(dlg.getByText("لم يصل رد بعد")).toBeVisible();
    await expect(dlg.getByRole("button", { name: "إلغاء" }).last()).toBeEnabled();
    await page.keyboard.press("Escape");
    await expect(dlg).toHaveCount(0);
  });

  test("bulk price update: after a minute without an answer the list is locked as outcome unknown, the dialog closes, and the lock survives a reload", async ({ page }) => {
    await page.clock.install();
    await hangServerActions(page);
    await page.goto("/design/inventory/price-lists?bulk=1");
    const dlg = page.getByRole("dialog");
    await dlg.getByRole("button", { name: "طبّق التحديث" }).click();
    await expect(dlg.getByRole("button", { name: "ارجع وعدّل" })).toBeDisabled(); // in flight: no way out yet
    await page.clock.fastForward("01:01");
    await expect(dlg.getByText("لم يصل رد بعد")).toBeVisible();
    await expect(dlg.getByText("لا نعرف إن كان التحديث قد طُبّق")).toBeVisible();
    await page.keyboard.press("Escape");
    await expect(dlg).toHaveCount(0);
    await page.getByRole("button", { name: "تحديث جماعي للأسعار" }).click();
    await expect(page.getByRole("dialog").getByText("لم نتأكد من نتيجة تحديث سابق")).toBeVisible();
    // m3-6: the guard is kept for the tab, so Back, a client navigation or a reload does not forget it
    await page.goto("/design/inventory/price-lists?bulk=1");
    await expect(page.getByRole("dialog").getByText("لم نتأكد من نتيجة تحديث سابق")).toBeVisible();
    await expect(page.getByRole("dialog").getByRole("button", { name: "طبّق التحديث" })).toBeDisabled();
  });
});

test.describe("labels: re-pricing through the real request path (m3-8)", () => {
  for (const [what, answer] of [
    ["a 500 that is not JSON", { status: 500, contentType: "text/html", body: "<h1>Internal Server Error</h1>" }],
    ["a refusal", { status: 200, contentType: "application/json", body: JSON.stringify({ ok: false, code: "FORBIDDEN" }) }],
  ] as const) {
    test(`${what}: the branch goes back, the banner says the prices are still from the main branch, Print stays on`, async ({ page }) => {
      let calls = 0;
      await page.route("**/api/inventory/lookup**", (route) => { calls++; return route.fulfill(answer); });
      await page.goto("/design/inventory/labels?layout=a4-3x8&live=1");
      const branch = page.getByRole("main").getByLabel("الفرع");
      await expect(branch).toHaveValue(/.+/);
      const before = await branch.inputValue();
      await branch.selectOption({ label: "فرع الخرطوم" });
      await expect(page.getByRole("alert").filter({ hasText: "تعذّر تحديث الأسعار" })).toContainText("بقيت الأسعار من قائمة «قطاعي» لفرع «الفرع الرئيسي»");
      expect(calls).toBeGreaterThan(0);
      await expect(branch).toHaveValue(before);
      await expect(page.getByTestId("label-priced-from")).toContainText("الفرع الرئيسي");
      await expect(page.getByRole("button", { name: "اطبع الملصقات" })).toBeEnabled();
    });
  }

  test("an answer: the labels take the branch's prices and the summary names the branch", async ({ page }) => {
    await page.route("**/api/inventory/lookup**", (route) => {
      const q = new URL(route.request().url()).searchParams.get("q") ?? "";
      const units: Record<string, { itemUnitId: string; amount: string | null }[]> = {
        SUG1: [{ itemUnitId: "aaaaaaaa-0000-4000-8000-000000000201", amount: "1750" }, { itemUnitId: "aaaaaaaa-0000-4000-8000-000000000202", amount: "36000" }],
        RICE5: [{ itemUnitId: "aaaaaaaa-0000-4000-8000-000000000203", amount: "9900" }],
        OIL1: [{ itemUnitId: "aaaaaaaa-0000-4000-8000-000000000204", amount: null }],
      };
      const items = (units[q] ?? []).length === 0 ? [] : [{
        id: q, code: q, nameAr: q, nameEn: null, kind: "stock", priceCurrency: "SDG", isWeighed: false, scaleCode: null, match: "code", matchedItemUnitId: null,
        units: units[q].map((u) => ({ itemUnitId: u.itemUnitId, unitId: "u", nameAr: "حبة", factor: "1", barcodes: [], price: u.amount === null ? null : { amount: u.amount, native: u.amount, currency: "SDG", source: "branch" } })),
      }];
      return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ ok: true, data: { items, warnings: [] }, warnings: [] }) });
    });
    await page.goto("/design/inventory/labels?layout=a4-3x8&live=1");
    await page.getByRole("main").getByLabel("الفرع").selectOption({ label: "فرع الخرطوم" });
    await expect(page.getByTestId("label-priced-from")).toContainText("فرع الخرطوم");
    await expect(page.getByText("1,750").first()).toBeVisible();
    await expect(page.getByRole("button", { name: "اطبع الملصقات" })).toBeEnabled();
  });
});
