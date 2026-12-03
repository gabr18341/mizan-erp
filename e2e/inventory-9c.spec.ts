import { expect, test } from "@playwright/test";

// T003 9c — previews (no database): O21 destinations for a branch-limited member, O22 per-unit decimals and the unit form switch.
const PICKER = "أضف صنفاً بالاسم أو الرمز أو الباركود";
const PIECE = "aaaaaaaa-0000-4000-8000-000000000001";
const KILO = "aaaaaaaa-0000-4000-8000-000000000003";
const item = (id: string, code: string, name: string, unitId: string, unitName: string) => ({ id, code, nameAr: name, nameEn: null, kind: "stock", priceCurrency: "SDG",
  isWeighed: false, scaleCode: null, match: "code", matchedItemUnitId: null, units: [{ itemUnitId: `${id}-u`, unitId, nameAr: unitName, factor: "1", barcodes: [], price: null }] });

test.describe("O21: a branch-limited member chooses a destination in another branch", () => {
  test("the new transfer of the Khartoum storekeeper lists the main branch's warehouses with their branch, and no 'needs both branches' notice", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfer-new?as=store");
    const to = page.getByRole("combobox", { name: "إلى مخزن" });
    await expect(to).toBeEnabled();
    await expect(to.getByRole("option", { name: "المخزن الرئيسي — الفرع الرئيسي", exact: true })).toHaveCount(1);
    await expect(to.getByRole("option", { name: "مخزن الخلف — الفرع الرئيسي", exact: true })).toHaveCount(1);
    await to.selectOption({ label: "المخزن الرئيسي — الفرع الرئيسي" });
    await expect(page.getByText("التحويل إلى فرع آخر يحتاج من يعمل على الفرعين")).toHaveCount(0);
  });
});

test.describe("O22: a quantity box takes its decimals from the unit", () => {
  test("a piece takes whole numbers (1.5 is refused at the field), a kilo takes 1.5", async ({ page }) => {
    await page.route("**/api/inventory/lookup**", (r) => {
      const q = new URL(r.request().url()).searchParams.get("q");
      const it = q === "SUG1" ? item("eeeeeeee-0000-4000-8000-000000000031", "SUG1", "سكر الأمل", PIECE, "حبة") : item("eeeeeeee-0000-4000-8000-000000000032", "LNT", "عدس سائب", KILO, "كيلو");
      return r.fulfill({ json: { ok: true, data: { items: [it], warnings: [] }, warnings: [] } });
    });
    await page.route("**/api/inventory/item-stock**", (r) => r.fulfill({ json: { ok: true, data: { itemId: new URL(r.request().url()).searchParams.get("item"), trackBatches: false, baseUnitId: "u", batches: [] }, warnings: [] } }));
    await page.goto("/design/inventory/stock/write-off-new");
    const picker = page.getByRole("combobox", { name: PICKER });
    await expect(picker).toBeEnabled();
    await picker.fill("SUG1");
    await picker.press("Enter");
    const sugar = page.getByLabel("الكمية — سكر الأمل", { exact: true });
    await expect(sugar).toHaveCount(1);
    await picker.fill("LNT");
    await picker.press("Enter");
    const lentils = page.getByLabel("الكمية — عدس سائب", { exact: true });
    await expect(lentils).toHaveCount(1);
    await sugar.fill("1.5");
    await lentils.fill("1.5");
    await lentils.press("Tab");
    await expect(sugar).toHaveAccessibleDescription(/هذه الوحدة لا تقبل كسوراً: اكتب عدداً صحيحاً/);
    await expect(lentils).not.toHaveAccessibleDescription(/لا تقبل كسوراً|خانة|خانات/);
    await expect(sugar).toHaveAttribute("aria-invalid", "true");
    await expect(lentils).not.toHaveAttribute("aria-invalid", "true");
  });

  test("the unit form has one switch «تقبل الكسور», off for a new unit", async ({ page }) => {
    await page.goto("/design/inventory/units");
    await page.getByRole("button", { name: "وحدة جديدة" }).click();
    const sw = page.getByRole("switch", { name: "تقبل الكسور" });
    await expect(sw).toBeVisible();
    await expect(sw).not.toBeChecked();
  });

  test("editing «كيلو» shows the switch on", async ({ page }) => {
    await page.goto("/design/inventory/units");
    await page.getByRole("button", { name: "عدّل كيلو", exact: true }).click();
    await expect(page.getByRole("switch", { name: "تقبل الكسور" })).toBeChecked();
  });
});
