import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";
import { notices } from "./notice";

// Nav round N3 (review I-3): a message that sends the user elsewhere takes him there and brings him back. The common chain: a sale is
// refused because the stock is short → «استلم مخزوناً» → the receipt voucher is saved and posted → «ارجع إلى حيث كنت» → the same sale
// (its saved draft) with its lines, and it posts. Not run here (no Supabase stack); locators read against the components' names.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
const PICKER = "أضف صنفاً بالاسم أو الرمز أو الباركود";

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

test.describe("fix links and the way back (nav round N3)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("stock short on a sale → receive stock → back on the same sale with its lines → it posts", async ({ page }) => {
    test.setTimeout(240_000);
    const email = testEmail("fix-chain");
    await page.goto("/signup");
    await page.getByLabel("البريد الإلكتروني").fill(email);
    await page.getByLabel("كلمة المرور").fill(PASSWORD);
    await page.getByRole("button", { name: "أنشئ الحساب" }).click();
    await page.waitForURL("**/onboarding", { timeout: 20_000 });
    await page.getByLabel("اسم الشركة").fill("بقالة الجزيرة");
    await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
    await page.getByRole("button", { name: "التالي" }).click();
    await page.getByRole("button", { name: "أنشئ الشركة" }).click();
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const companyId = page.url().split("/").pop()!;
    // an item with a price and NO stock (a new company does not allow negative stock: O37)
    const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
    const signed = await owner.auth.signInWithPassword({ email, password: PASSWORD });
    if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
    const unit = (await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single()).data as { id: string };
    const list = (await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single()).data as { id: string };
    const code = `SGR${stamp().slice(-6)}`;
    const made = await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
      code, name_ar: "سكر الأمل", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
      units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
    } });
    if (made.error) throw new Error(`item_upsert: ${made.error.message}`);

    // 1. the sale is refused: the stock is short; the banner carries «استلم مخزوناً», back to this sale's saved draft
    await page.goto(`/${companyId}/sales/new`);
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill(code);
    await picker.press("Enter");
    const qty = page.getByLabel("الكمية سكر الأمل", { exact: true });
    await expect(qty).toHaveCount(1);
    await qty.fill("2");
    await expect(page.getByTestId("sale-total")).toContainText("10,000");
    await clickHydrated(page.getByRole("button", { name: "اعتمد البيع" }));
    const fix = notices(page, "error").getByRole("link", { name: "استلم مخزوناً", exact: true });
    await expect(fix).toBeVisible({ timeout: 20_000 });
    await expect(fix).toHaveAttribute("href", new RegExp(`^/${companyId}/inventory/receipt-vouchers/new\\?return=${encodeURIComponent(`/${companyId}/sales/new?draft=`)}`));

    // 2. the receipt voucher: the way back is offered on the new voucher, kept on its own page, and after posting
    await fix.click();
    await expect(page.getByRole("heading", { level: 1, name: "إذن إضافة جديد" })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole("link", { name: "ارجع إلى حيث كنت" })).toBeVisible();
    const vPicker = page.getByRole("combobox", { name: PICKER });
    await vPicker.fill(code);
    await vPicker.press("Enter");
    const vQty = page.getByLabel(/^الكمية — سكر الأمل/).last();
    await expect(vQty).toBeVisible();
    await vQty.fill("10");
    const cost = page.getByLabel(/^تكلفة الوحدة — سكر الأمل/);
    if (await cost.count()) await cost.fill("3000");
    await clickHydrated(page.getByRole("button", { name: "احفظ المسودة" }));
    await expect(page).toHaveURL(/\/inventory\/receipt-vouchers\/[0-9a-f-]{36}\?.*return=/, { timeout: 20_000 });
    await clickHydrated(page.getByRole("button", { name: "رحّل إذن الإضافة" }));
    await page.getByRole("dialog").getByRole("button", { name: "رحّل إذن الإضافة" }).click();
    await expect(page.getByText("رُحِّل الإذن.")).toBeVisible({ timeout: 20_000 });

    // 3. back on the same sale (its draft): the line is there, and it posts now
    await page.getByRole("link", { name: "ارجع إلى حيث كنت" }).click();
    await expect(page).toHaveURL(new RegExp(`/${companyId}/sales/new\\?draft=[0-9a-f-]{36}`), { timeout: 20_000 });
    await expect(page.getByLabel("الكمية سكر الأمل", { exact: true })).toHaveValue(/^2(\.0+)?$/);
    await clickHydrated(page.getByRole("button", { name: "اعتمد البيع" }));
    await expect(page).toHaveURL(new RegExp(`/${companyId}/sales/invoices/[0-9a-f-]{36}`), { timeout: 30_000 });
  });
  // Final review S4: the first sale of a company with no items is not a dead end. Not run here (no Supabase stack).
  test("empty catalogue: the sale form offers «أضف صنفاً» → new item → back on the sale with its form kept", async ({ page }) => {
    test.setTimeout(180_000);
    const email = testEmail("fix-items");
    await page.goto("/signup");
    await page.getByLabel("البريد الإلكتروني").fill(email);
    await page.getByLabel("كلمة المرور").fill(PASSWORD);
    await page.getByRole("button", { name: "أنشئ الحساب" }).click();
    await page.waitForURL("**/onboarding", { timeout: 20_000 });
    await page.getByLabel("اسم الشركة").fill("بقالة النيل");
    await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
    await page.getByRole("button", { name: "التالي" }).click();
    await page.getByRole("button", { name: "أنشئ الشركة" }).click();
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const companyId = page.url().split("/").pop()!;

    await page.goto(`/${companyId}/sales/new`);
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill("سكر");
    // «لا صنف بهذا الاسم أو الكود» is information (an info Alert = a polite status), not an alert
    const fix = page.getByRole("status").getByRole("link", { name: "أضف صنفاً", exact: true });
    await expect(fix).toBeVisible({ timeout: 20_000 });
    await expect(fix).toHaveAttribute("href", `/${companyId}/inventory/items/new?return=${encodeURIComponent(`/${companyId}/sales/new`)}`);

    await fix.click();
    await expect(page.getByRole("heading", { level: 1, name: "صنف جديد" })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole("link", { name: "ارجع إلى حيث كنت" })).toBeVisible();
    await page.getByLabel("الرمز", { exact: true }).fill(`SGR${stamp().slice(-6)}`);
    await page.getByLabel("الاسم بالعربية").fill("سكر النيل");
    await page.getByLabel("الوحدة الأساسية").selectOption({ label: "حبة" });
    await clickHydrated(page.getByRole("button", { name: "احفظ الصنف" }));
    // the saved item's page keeps the way back
    await expect(page).toHaveURL(/\/inventory\/items\/[0-9a-f-]{36}\?.*return=/, { timeout: 20_000 });
    await page.getByRole("link", { name: "ارجع إلى حيث كنت" }).click();
    await expect(page).toHaveURL(new RegExp(`/${companyId}/sales/new`), { timeout: 20_000 });
  });
});
