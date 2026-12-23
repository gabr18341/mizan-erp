import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// The customers screen and the links that lead to it (nav round N1), against a real database (CI: local stack). NOT RUN in the
// implementer's environment (no Supabase stack): every locator was read against the components' accessible names.
// - the list's empty state offers «أضف عميلاً»; the new customer's phone is normalised for WhatsApp; the row links to his page;
// - the owner's example: the invoice's «لا يوجد رقم هاتف…» carries «أضف رقم الهاتف», which opens the phone field and comes back to the
//   invoice, where «إرسال واتساب» is then enabled;
// - the sale form's «أضف عميلاً» adds a customer in a dialog and chooses him.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

type World = { companyId: string; owner: SupabaseClient; itemCode: string };

/** An owner with a company and an item sold at 5,000 with 100 in stock. */
async function world(page: Page): Promise<World> {
  const email = testEmail("customers-owner");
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
  const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await owner.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  const wh = must(await owner.from("warehouses").select("code").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { code: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  const itemCode = `RIC${stamp().slice(-6)}`;
  must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code: itemCode, name_ar: "أرز النيل 1 كيلو", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
  } }), "item_upsert");
  must(await owner.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [{ warehouse_code: wh.code, item_code: itemCode, unit: "حبة", qty: "100", unit_cost: "3000" }] }), "opening");
  return { companyId, owner, itemCode };
}

test.describe("customers (nav round N1)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the list's empty state adds a customer, whose phone is saved for WhatsApp, and his row opens his page", async ({ page }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}/sales`);
    await page.getByRole("link", { name: /^العملاء/ }).first().click();
    await expect(page).toHaveURL(new RegExp(`/${w.companyId}/sales/customers$`));
    await expect(page.getByText(/لا عملاء بعد غير العميل النقدي/)).toBeVisible();
    await page.getByRole("link", { name: "أضف عميلاً" }).first().click();
    await expect(page).toHaveURL(/\/sales\/customers\/new$/);
    await page.getByLabel("اسم العميل", { exact: true }).fill("سعاد علي");
    await page.getByLabel("رقم الهاتف", { exact: true }).fill("0912 345 678");
    await expect(page.getByText("سيُحفظ بالشكل +249912345678.")).toBeVisible();
    await page.getByRole("button", { name: "احفظ العميل" }).click();
    await expect(page).toHaveURL(/\/sales\/customers\/[0-9a-f-]{36}\?saved=1$/, { timeout: 20_000 });
    await expect(page.getByText("حُفظ العميل.")).toBeVisible();
    // the new-customer page is kept alive but hidden (cacheComponents / Activity) with its own phone field: the visible one is this page's
    await expect(page.getByLabel("رقم الهاتف", { exact: true }).filter({ visible: true })).toHaveValue("+249912345678");

    await page.goto(`/${w.companyId}/sales/customers`);
    await page.getByRole("link", { name: "سعاد علي" }).click();
    await expect(page.getByRole("heading", { level: 1 })).toHaveText("سعاد علي");
  });

  test("the invoice's «أضف رقم الهاتف» opens the phone field and comes back to the invoice, where WhatsApp is then enabled", async ({ page }) => {
    const w = await world(page);
    const c = must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "عمر بلا هاتف", currency: "SDG" } }), "customer") as { id: string };
    await page.goto(`/${w.companyId}/sales/new`);
    await pickOption(selectField(page, "العميل"), "عمر بلا هاتف");
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill(w.itemCode);
    await picker.press("Enter");
    await expect(page.getByTestId("sale-total")).toContainText("5,000");
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}\?saved=1$/, { timeout: 20_000 });
    const invoiceUrl = new URL(page.url());

    await expect(page.getByRole("button", { name: "إرسال واتساب" })).toBeDisabled();
    await expect(page.getByText(/لا يوجد رقم هاتف لهذا العميل/)).toBeVisible();
    await page.getByRole("link", { name: "أضف رقم الهاتف" }).click();
    await expect(page).toHaveURL(new RegExp(`/sales/customers/${c.id}\\?.*focus=phone`));
    const phone = page.getByLabel("رقم الهاتف", { exact: true });
    await expect(phone).toBeFocused();
    await phone.fill("0912345678");
    await page.getByRole("button", { name: "احفظ العميل" }).click();
    await expect(page).toHaveURL((u) => u.pathname === invoiceUrl.pathname, { timeout: 20_000 });
    await expect(page.getByRole("button", { name: "إرسال واتساب" })).toBeEnabled();
    const saved = must(await w.owner.from("customers").select("phone").eq("id", c.id).single(), "customer phone") as { phone: string };
    expect(saved.phone).toBe("+249912345678");
  });

  test("a WhatsApp number that cannot be opened (T009): the invoice names it, opens its field, and sends once it is corrected; found by that number and the English name", async ({ page }) => {
    const w = await world(page);
    // as a file writes it: the database takes it, WhatsApp does not
    const c = must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "مطعم السلام", currency: "SDG", phone: "+249912345678", whatsapp: "0212345678", name_en: "Al Salam Restaurant" } }), "customer") as { id: string };
    await page.goto(`/${w.companyId}/sales/new`);
    await pickOption(selectField(page, "العميل"), "salam rest", /مطعم السلام/);
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill(w.itemCode);
    await picker.press("Enter");
    await expect(page.getByTestId("sale-total")).toContainText("5,000");
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}\?saved=1$/, { timeout: 20_000 });
    const invoiceUrl = new URL(page.url());
    await expect(page.getByRole("button", { name: "إرسال واتساب" })).toBeDisabled();
    await expect(page.getByText(/رقم واتساب المسجّل لهذا العميل لا يصلح/)).toBeVisible();
    await page.getByRole("link", { name: "صحّح رقم واتساب" }).click();
    await expect(page).toHaveURL(new RegExp(`/sales/customers/${c.id}\\?.*focus=whatsapp`));
    const number = page.getByLabel("رقم واتساب", { exact: true });
    await expect(number).toBeFocused();
    await number.fill("12345");
    await number.blur();
    await expect(page.getByText(/اكتب رقماً سودانياً \(مثل 0912345678\) أو رقماً دولياً/)).toBeVisible();
    await number.fill("0999888777");
    await expect(page.getByText("سيُحفظ بالشكل +249999888777.")).toBeVisible();
    await page.getByRole("button", { name: "احفظ العميل" }).click();
    await expect(page).toHaveURL((u) => u.pathname === invoiceUrl.pathname, { timeout: 20_000 });
    await expect(page.getByRole("button", { name: "إرسال واتساب" })).toBeEnabled();
    for (const q of ["0999888777", "salam"]) {
      await page.goto(`/${w.companyId}/sales/customers?q=${q}`);
      await expect(page.getByRole("link", { name: "مطعم السلام" })).toBeVisible({ timeout: 20_000 });
    }
  });

  test("the sale form's «أضف عميلاً» adds a customer in a dialog and chooses him", async ({ page }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}/sales/new`);
    await page.getByRole("button", { name: "أضف عميلاً" }).click();
    const dialog = page.getByRole("dialog", { name: "عميل جديد" });
    await dialog.getByLabel("اسم العميل", { exact: true }).fill("خالد الطيب");
    await dialog.getByLabel("رقم الهاتف", { exact: true }).fill("0991234567");
    await dialog.getByRole("button", { name: "احفظ العميل" }).click();
    await expect(page.getByText("أُضيف العميل «خالد الطيب» واختير لهذه الفاتورة.")).toBeVisible({ timeout: 20_000 });
    const created = must(await w.owner.from("customers").select("id").eq("company_id", w.companyId).eq("name", "خالد الطيب").single(), "new customer") as { id: string };
    // the searchable select shows the chosen customer's name
    await expect(selectField(page, "العميل")).toHaveValue("خالد الطيب");
    expect(created.id).toBeTruthy();
  });
});
