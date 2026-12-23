import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { recordAnyway } from "./negative-cash-dialog";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase, readBody } from "./support";

// T009 A against a real database (CI: local stack; elsewhere it names why it skips): the party and company fields typed on their screens, read back on the
// page, on the paper beside their own label, and in the exported file; the categories' round trip from a form and back; the credit notice before a post
// that it does not stop; a voucher's name found by the search and printed in its box; a branch manager who is not shown an employee's contact data.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });

const must = <T,>(r: { data: T; error: { message: string; details?: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message} ${r.error.details ?? ""}`);
  return r.data;
};
type Id = { id: string };
type World = { companyId: string; db: SupabaseClient; rpc: (name: string, args: object) => Promise<Id>; one: (table: string, cols: string, where: object) => Promise<Id & Record<string, string>> };

async function world(page: Page): Promise<World> {
  const [local, domain] = E2E_EMAIL.split("@");
  const email = `${local}+e2e-fields${stamp()}@${domain}`;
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
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  if ((await db.auth.signInWithPassword({ email, password: PASSWORD })).error) throw new Error("fixture sign-in");
  return {
    companyId, db,
    rpc: async (name, args) => must(await db.rpc(name, { p_company_id: companyId, ...args }), name) as Id,
    one: async (table, cols, where) => must(await db.from(table).select(cols).eq("company_id", companyId).match(where as Record<string, unknown>).limit(1).single(), table) as unknown as Id & Record<string, string>,
  };
}
/** An item at 5,000 with 100 in stock. */
async function item(w: World) {
  const wh = await w.one("warehouses", "id,branch_id,code", { kind: "normal" }), unit = await w.one("units", "id", { name_ar: "حبة" }), list = await w.one("price_lists", "id", { is_default: true });
  const code = `FLD${stamp().slice(-6)}`;
  const it = await w.rpc("item_upsert", { p_item: { code, name_ar: "أرز النيل", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }] } });
  await w.rpc("opening_stock_apply", { p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "100", unit_cost: "3000" }] });
  return { code, wh, unit, line: { item_id: it.id, item_unit_id: (await w.one("item_units", "id", { item_id: it.id })).id, qty: 1, unit_price: 5000 } };
}
/** The paper of a page holds each label beside its own value, and none of the `gone` labels. */
async function onPaper(page: Page, rows: Record<string, string>, gone: string[] = []) {
  const paper = page.locator("article.mz-pd");
  await expect(paper).toHaveCount(1, { timeout: 20_000 });
  const found = await paper.locator("dt").evaluateAll((dts) => dts.map((dt) => [dt.textContent?.trim(), dt.nextElementSibling?.textContent?.trim()]));
  for (const [label, value] of Object.entries(rows)) expect(found, `${label}: ${value}`).toContainEqual([label, value]);
  for (const label of gone) expect(found.map(([l]) => l), label).not.toContain(label);
  return paper;
}
const seen = (page: Page, label: string): Locator => page.getByLabel(label, { exact: true }).filter({ visible: true });

test.describe("party and company fields (T009)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("a customer's fields: a category added from the form and back, the WhatsApp number used, the English name printed, the file, the filter", async ({ page }) => {
    const w = await world(page);
    const base = `/${w.companyId}`;
    await page.goto(`${base}/sales/customers/new`);
    // to the categories and back to the form
    await clickHydrated(page.getByRole("link", { name: "التصنيفات", exact: true }).filter({ visible: true }));
    await expect(page.getByRole("heading", { level: 1, name: "تصنيفات العملاء" })).toBeVisible({ timeout: 20_000 });
    await clickHydrated(page.getByRole("button", { name: "أضف تصنيفاً" }));
    const dialog = page.getByRole("dialog", { name: "تصنيف عملاء جديد" });
    await dialog.getByLabel("الاسم بالعربية").fill("مطاعم");
    await dialog.getByRole("button", { name: "احفظ" }).click();
    await expect(page.getByTestId("category-مطاعم")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: "ارجع إلى حيث كنت" }).click();
    await expect(page).toHaveURL(/\/sales\/customers\/new/);

    await seen(page, "اسم العميل").fill("مطعم السلام");
    await seen(page, "رقم الهاتف").fill("0912345678");
    await seen(page, "رقم واتساب").fill("0999888777");
    await seen(page, "هاتف ثانٍ").fill("0155443322");
    await seen(page, "المدينة أو المنطقة").fill("كسلا");
    await seen(page, "الاسم بالإنجليزية").fill("Al Salam Restaurant");
    await seen(page, "التصنيف").selectOption({ label: "مطاعم" });
    await seen(page, "رقم الجواز").fill("P7654321");
    await page.getByRole("button", { name: "احفظ العميل" }).filter({ visible: true }).click();
    await expect(page).toHaveURL(/\/sales\/customers\/[0-9a-f-]{36}\?/, { timeout: 20_000 });
    const id = new URL(page.url()).pathname.split("/").pop()!;
    expect(must(await w.db.from("customers").select("city,phone2,whatsapp,name_en").eq("id", id).single(), "customer")).toEqual({ city: "كسلا", phone2: "+249155443322", whatsapp: "+249999888777", name_en: "Al Salam Restaurant" });
    await page.goto(`${base}/sales/customers/${id}`);
    await expect(seen(page, "المدينة أو المنطقة")).toHaveValue("كسلا");
    await expect(seen(page, "رقم الجواز")).toHaveValue("P7654321");

    // the filter of the list, and the file of the same filter: every field but the passport number
    await w.rpc("customer_upsert", { p_customer: { name: "عميل آخر", currency: "SDG", city: "دنقلا" } });
    await page.goto(`${base}/sales/customers?city=${encodeURIComponent("كسلا")}`);
    await expect(page.getByRole("link", { name: "مطعم السلام" })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole("link", { name: "عميل آخر" })).toHaveCount(0);
    const file = await (await page.request.get(`/api/sales/export/customers?company=${w.companyId}&city=${encodeURIComponent("كسلا")}`)).text();
    expect(file).toContain('كسلا,مطاعم,="+249155443322",="+249999888777",Al Salam Restaurant');
    expect(file).not.toMatch(/P7654321|عميل آخر/);

    // the invoice: WhatsApp opens on his WhatsApp number; the footer and the account under it; the English name on the bilingual link alone
    const it = await item(w);
    await w.rpc("company_update_settings", { p_settings: { invoice_footer: "ترد البضاعة خلال 3 أيام\nمع أصل الفاتورة" } });
    await w.rpc("company_update_settings", { p_settings: { print_bank_accounts: [{ bank_name: "بنك النيل", account_name: "بقالة النيل", account_no: "0012345" }] } });
    const invoice = await w.rpc("sales_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id: it.wh.id, customer_id: id, lines: [it.line], payments: [{ method: "cash", amount: 5000, currency: "SDG" }] } });
    await w.rpc("sales_invoice_post", { p_invoice_id: invoice.id });
    await page.goto(`${base}/print/sales_invoice/${invoice.id}`);
    const paper = await onPaper(page, { "العميل": "مطعم السلام", "البنك": "بنك النيل", "اسم الحساب": "بقالة النيل", "رقم الحساب": "0012345" }, ["الآيبان"]);
    await expect(paper).toContainText("ترد البضاعة خلال 3 أيام");
    await expect(paper).not.toContainText("P7654321");
    await expect(paper).not.toContainText("Al Salam Restaurant");
    const token = must(await w.db.rpc("share_link_create", { p_company_id: w.companyId, p_doc_type: "sales_invoice", p_doc_id: invoice.id }), "share") as unknown as string;
    await page.goto(`/share/${token}?lang=both`);
    await expect(page.locator("article.mz-pd")).toContainText("Al Salam Restaurant");
  });

  test("the company prints its footer and bank account from its settings page, and stops printing them", async ({ page }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}/settings/company`);
    await seen(page, "النص").fill("الدفع خلال أسبوع\nشكراً لكم");
    await clickHydrated(page.getByRole("button", { name: "احفظ التذييل" }));
    await expect(page.getByText("حُفظ.").first()).toBeVisible({ timeout: 20_000 });
    await seen(page, "اسم البنك").fill("بنك النيل");
    await seen(page, "اسم صاحب الحساب").fill("بقالة النيل");
    await seen(page, "رقم الحساب").fill("0012345");
    await page.getByRole("button", { name: "احفظ الحساب البنكي" }).click();
    const settings = async () => (must(await w.db.from("companies").select("settings").eq("id", w.companyId).single(), "settings") as { settings: Record<string, unknown> }).settings;
    await expect.poll(settings, { timeout: 20_000 }).toMatchObject({ invoice_footer: "الدفع خلال أسبوع\nشكراً لكم", print_bank_accounts: [{ bank_name: "بنك النيل", account_name: "بقالة النيل", account_no: "0012345" }] });
    await seen(page, "النص").fill("");
    await page.getByRole("button", { name: "احفظ التذييل" }).click();
    await expect.poll(async () => "invoice_footer" in (await settings()), { timeout: 20_000 }).toBe(false);
  });

  test("an imported supplier with a credit limit: said before a purchase that passes it, which still posts; his page shows used and left; the filter keeps him", async ({ page }) => {
    const w = await world(page);
    const it = await item(w);
    const base = `/${w.companyId}`;
    await page.goto(`${base}/purchases/suppliers/new`);
    await seen(page, "الاسم").fill("مصنع قوانغتشو");
    await seen(page, "محلي أو مستورد").selectOption({ label: "مستورد" });
    await seen(page, "الدولة").selectOption("CN");
    await seen(page, "التصنيف").selectOption({ label: "بضائع" });
    await seen(page, "حد الائتمان (SDG)").fill("10000");
    await clickHydrated(page.getByRole("button", { name: "احفظ المورد" }));
    await expect(page).toHaveURL(/\/purchases\/suppliers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    const id = new URL(page.url()).pathname.split("/").pop()!;
    expect(must(await w.db.from("suppliers").select("supplier_kind,country,credit_limit").eq("id", id).single(), "supplier")).toEqual({ supplier_kind: "imported", country: "CN", credit_limit: 10000 });

    await page.goto(`${base}/purchases/invoices/new`);
    await pickOption(selectField(page, "المورد"), "مصنع قوانغتشو");
    const picker = page.getByRole("combobox", { name: "ابحث عن صنف أو امسح الباركود" });
    await picker.fill(it.code);
    await picker.press("Enter");
    await page.getByLabel("كمية أرز النيل").fill("4");
    await page.getByLabel("سعر شراء أرز النيل").fill("2500");
    await expect(page.getByTestId("supplier-over-limit")).toHaveCount(0); // 10,000 is the limit itself
    await page.getByLabel("سعر شراء أرز النيل").fill("3000");
    await expect(page.getByTestId("supplier-over-limit")).toContainText("12,000", { timeout: 20_000 });
    await page.getByRole("button", { name: "رحّل الفاتورة" }).click();
    await expect(page.getByTestId("purchase-posted")).toBeVisible({ timeout: 20_000 });

    await page.goto(`${base}/purchases/suppliers/${id}`);
    await expect(page.getByTestId("supplier-credit-used")).toContainText("12,000", { timeout: 20_000 });
    await expect(page.getByTestId("supplier-credit-left")).toHaveText(/^\D*0(\.00)?\D*$/);
    await w.rpc("supplier_upsert", { p_supplier: { name: "مورد محلي", supplier_kind: "local", country: "SD" } });
    await page.goto(`${base}/purchases/suppliers?kind=imported`);
    await expect(page.getByRole("link", { name: "مصنع قوانغتشو" })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole("link", { name: "مورد محلي" })).toHaveCount(0);
    const file = await (await page.request.get(`/api/purchases/export/suppliers?company=${w.companyId}&country=CN`)).text();
    expect(file).toContain("مستورد,الصين,بضائع,10000");
    expect(file).not.toContain("مورد محلي");
  });

  test("an expense paid to someone who is no party: found by his name, printed in the payee's box; a branch's city and a warehouse's address on a transfer", async ({ page }) => {
    const w = await world(page);
    const base = `/${w.companyId}`;
    await page.goto(`${base}/expense`);
    await page.getByLabel(/^المبلغ/).fill("1500");
    await page.getByLabel(/^دفعته إلى/).fill("بدر الدين صالح");
    await clickHydrated(page.getByRole("button", { name: "سجّل المصروف" }));
    await recordAnyway(page); // the box is new and empty
    await expect(page.getByText("تم تسجيل المصروف")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByTestId("recent-activity")).toContainText("بدر الدين صالح");
    await page.goto(`${base}/accounting/vouchers?q=${encodeURIComponent("بدر")}`);
    await expect(page.getByRole("cell", { name: "بدر الدين صالح" })).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: /^EXP-/ }).click();
    await expect(page).toHaveURL(/\/accounting\/vouchers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await onPaper(page, { "دُفع إلى": "بدر الدين صالح" });
    await page.goto(`${base}/accounting/vouchers?q=${encodeURIComponent("لا أحد")}`);
    await expect(page.getByText("لا سندات بهذا البحث.")).toBeVisible({ timeout: 20_000 });

    const it = await item(w);
    const branch = await w.one("branches", "id", {});
    await w.rpc("branch_upsert", { p_branch: { id: branch.id, city: "كسلا" } });
    await w.rpc("warehouse_upsert", { p_warehouse: { id: it.wh.id, address: "المنطقة الصناعية" } });
    const second = await w.rpc("warehouse_upsert", { p_warehouse: { branch_id: branch.id, code: "WH2", name_ar: "مخزن الخلف", address: "سوبا" } });
    const transfer = await w.rpc("stock_transfer_save_draft", { p_transfer: { source_warehouse_id: it.wh.id, dest_warehouse_id: second.id, lines: [{ item_id: it.line.item_id, unit_id: it.unit.id, qty: 5 }] } });
    await page.goto(`${base}/inventory/transfers/${transfer.id}`);
    await onPaper(page, { "عنوان المصدر": "المنطقة الصناعية", "مكان التسليم": "سوبا" });
    const quote = await w.rpc("sales_quote_save", { p_quote: { branch_id: branch.id, customer_id: (await w.rpc("customer_upsert", { p_customer: { name: "زبون", currency: "SDG" } })).id, valid_until: "2099-12-31", lines: [it.line] } });
    await page.goto(`${base}/print/sales_quote/${quote.id}`);
    await expect(page.locator("article.mz-pd")).toContainText("كسلا");
  });

  test("an employee's contact data: written by the owner, neither shown nor sent to a branch manager", async ({ page, browser }) => {
    const w = await world(page);
    const base = `/${w.companyId}`;
    const branch = await w.one("branches", "id", {});
    const employee = await w.rpc("employee_upsert", { p_employee: { full_name: "خالد عثمان", branch_id: branch.id, hired_on: "2025-01-01" } });
    await page.goto(`${base}/hr/employees/${employee.id}`);
    await page.getByTestId("employee-email").fill("khalid@example.com");
    await page.getByTestId("employee-emergencyName").fill("عثمان خالد");
    await page.getByTestId("employee-emergencyPhone").fill("0912000001");
    await clickHydrated(page.getByTestId("employee-save"));
    await expect(page.getByText("حُفظت بيانات الموظف.")).toBeVisible({ timeout: 20_000 });
    expect(must(await w.db.from("employee_contact").select("email,emergency_name").eq("employee_id", employee.id).single(), "contact")).toEqual({ email: "khalid@example.com", emergency_name: "عثمان خالد" });

    const [local, domain] = E2E_EMAIL.split("@");
    const email = `${local}+e2e-fieldsmgr${stamp()}@${domain}`;
    await page.goto(`${base}/settings/members`);
    await page.getByLabel("البريد الإلكتروني").fill(email);
    await page.getByLabel("الدور").selectOption("branch_manager");
    await page.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
    await page.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
    const invite = await page.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
    const context = await browser.newContext();
    const manager = await context.newPage();
    await manager.goto(invite);
    await manager.getByRole("link", { name: "أنشئ حساباً" }).click();
    await manager.getByLabel("البريد الإلكتروني").fill(email);
    await manager.getByLabel("كلمة المرور").fill(PASSWORD);
    await manager.getByRole("button", { name: "أنشئ الحساب" }).click();
    await manager.getByRole("button", { name: "اقبل الدعوة" }).click();
    await expect(manager.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
    const bodies: Promise<{ text: string }>[] = [];
    manager.on("response", (r) => { if (r.url().includes(w.companyId)) bodies.push(readBody(r, context)); });
    await manager.goto(`${base}/hr/employees/${employee.id}`);
    await manager.waitForLoadState("networkidle");
    await expect(manager.getByTestId("employee-email")).toHaveCount(0);
    for (const b of await Promise.all(bodies)) expect(b.text).not.toContain("khalid@example.com");
    const theirs = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
    if ((await theirs.auth.signInWithPassword({ email, password: PASSWORD })).error) throw new Error("manager sign-in");
    expect(must(await theirs.from("employee_contact").select("id"), "contact as a manager")).toEqual([]);
  });
});
