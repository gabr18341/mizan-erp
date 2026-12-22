import { readFileSync } from "node:fs";
import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Download, Page } from "@playwright/test";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T7-E (Tasks 14 and 15) against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips). Written for CI;
// not run where it was written (no browser or database there). One report (the debts, then a customer's statement), one list (the
// customers, whose phone keeps its leading zero) and one refused member (a cashier: no file, the same refusal the page gives).
// A download link is a plain anchor, so no hydration is waited for before clicking it.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const PHONE = { width: 390, height: 844 };
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
const DOWNLOAD = "نزّل Excel (CSV)";

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

type World = { companyId: string; owner: SupabaseClient; itemCode: string; customer: { id: string; code: string; name: string } };

/** An owner with a company, an item sold at 5,000 with 100 in stock, and a credit customer whose phone starts with a zero (as statement-share.spec.ts). */
async function world(page: Page): Promise<World> {
  const email = testEmail("exports-owner");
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
  const itemCode = `EXP${stamp().slice(-6)}`;
  must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code: itemCode, name_ar: "أرز النيل 1 كيلو", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
  } }), "item_upsert");
  must(await owner.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [{ warehouse_code: wh.code, item_code: itemCode, unit: "حبة", qty: "100", unit_cost: "3000" }] }), "opening");
  const upserted = must(await owner.rpc("customer_upsert", { p_company_id: companyId, p_customer: {
    name: "محمد أحمد", phone: "0912345678", currency: "SDG", credit_limit: 1000000, payment_terms_days: 30,
  } }), "customer_upsert") as { id: string };
  const customer = must(await owner.from("customers").select("id,code,name").eq("id", upserted.id).single(), "customer") as { id: string; code: string; name: string };
  return { companyId, owner, itemCode, customer };
}

/** A sale of 2 of the item (10,000) to the customer, all on credit, posted. */
async function creditSale(page: Page, w: World) {
  await page.goto(`/${w.companyId}/sales/new`);
  await pickOption(selectField(page, "العميل"), w.customer.code, w.customer.name);
  const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
  await expect(picker).toBeEnabled();
  await picker.fill(w.itemCode);
  await picker.press("Enter");
  const qty = page.getByLabel("الكمية أرز النيل 1 كيلو", { exact: true });
  await expect(qty).toHaveCount(1);
  await qty.fill("2");
  await expect(page.getByTestId("sale-total")).toContainText("10,000");
  await page.getByRole("combobox", { name: "طريقة الدفع" }).selectOption("credit");
  await expect(page.getByTestId("sale-remaining")).toHaveText("المدفوع يساوي الإجمالي");
  await page.getByRole("button", { name: "اعتمد البيع" }).click();
  await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}\?saved=1$/, { timeout: 20_000 });
}

/** A cashier (pos.use only: no customers, no cost) the owner invites on the main branch, signed up and accepted in a phone context of his own. */
async function cashier(owner: Page, browser: Browser, companyId: string): Promise<Page> {
  const email = testEmail("cashier");
  await owner.goto(`/${companyId}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption("cashier");
  await owner.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await owner.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await owner.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const page = await (await browser.newContext({ viewport: PHONE, isMobile: true, hasTouch: true })).newPage();
  await page.goto(link);
  await page.getByRole("link", { name: "أنشئ حساباً" }).click();
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.getByRole("button", { name: "اقبل الدعوة" }).click();
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return page;
}

/** The bytes of a download, checked to begin with the UTF-8 BOM, and its lines (a BOM-free text split on CRLF, the empty last line dropped). */
async function fileOf(download: Download): Promise<{ lines: string[]; text: string }> {
  const bytes = readFileSync((await download.path())!);
  expect([...bytes.subarray(0, 3)]).toEqual([0xef, 0xbb, 0xbf]);
  const text = bytes.subarray(3).toString("utf8");
  return { text, lines: text.split("\r\n").filter((l) => l !== "") };
}

/** Clicks the page's download link and returns the file. */
async function download(page: Page): Promise<{ lines: string[]; text: string; name: string }> {
  const [d] = await Promise.all([page.waitForEvent("download"), page.getByRole("link", { name: DOWNLOAD, exact: true }).click()]);
  return { ...(await fileOf(d)), name: d.suggestedFilename() };
}

test.describe("Excel (CSV) exports", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the debts, a statement, the customers and the items download with a BOM, the customer's line and figures that add up; a phone keeps its zero; a cashier gets only what his pages show", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    await creditSale(page, w);

    // «الديون»: the customer's row, his balance a plain number
    await page.goto(`/${w.companyId}/sales/debts`);
    await expect(page.getByTestId(`debt-${w.customer.code}`)).toContainText("10,000");
    const debts = await download(page);
    expect(debts.name).toMatch(/^sales-ar-aging-\d{4}-\d{2}-\d{2}\.csv$/);
    expect(debts.lines[0]).toBe("الرمز,العميل,العملة,عليه,لم يحِن أجلها,1–30,31–60,61–90,أكثر من 90,متأخر");
    const row = debts.lines.find((l) => l.includes("محمد أحمد"));
    expect(row, debts.text).toBeTruthy();
    const cells = row!.split(",");
    expect(cells[2]).toBe("SDG");
    expect(Number(cells[3])).toBe(10000);
    // every figure of the file is a number Excel can add up: no separator, no currency sign, no Arabic-Indic digit
    expect(cells.slice(3).every((c) => /^-?\d+(\.\d+)?$/.test(c))).toBe(true);
    expect(debts.text).not.toMatch(/[٠-٩]/);

    // the customer's statement: the opening line carries his name, the invoice is a debit of 10,000, the closing balance is 10,000
    await page.goto(`/${w.companyId}/sales/customers/${w.customer.id}/statement`);
    const statement = await download(page);
    expect(statement.name).toMatch(/^sales-statement-\d{4}-\d{2}-\d{2}\.csv$/);
    expect(statement.lines[0]).toBe("التاريخ,المستند,البيان,عليه,له,الرصيد");
    expect(statement.lines[1]).toContain("محمد أحمد");
    const invoice = statement.lines.find((l) => l.includes("فاتورة"));
    expect(invoice, statement.text).toBeTruthy();
    // the last three fields, read from the end: a description that holds a comma is quoted and would shift a split from the front
    expect(invoice!.split(",").slice(-3).map(Number)).toEqual([10000, 0, 10000]);
    expect(statement.lines.at(-1)!.split(",").at(-1)).toBe("10000");

    // the customers list: the phone keeps its leading zero in the file (written ="0912…"), the balance is a number, no national ID column
    await page.goto(`/${w.companyId}/sales/customers`);
    const customers = await download(page);
    expect(customers.name).toMatch(/^sales-customers-\d{4}-\d{2}-\d{2}\.csv$/);
    expect(customers.lines[0]).toContain("رقم الهاتف");
    expect(customers.lines[0]).not.toContain("الرقم الوطني");
    const customerRow = customers.lines.find((l) => l.includes("محمد أحمد"));
    expect(customerRow, customers.text).toBeTruthy();
    expect(customerRow).toContain('="0912345678"');
    expect(customerRow!.split(",")).toContain("10000");

    // the items list: the item with its stock; the owner holds the cost view, so the cost columns are there
    await page.goto(`/${w.companyId}/inventory/items`);
    const items = await download(page);
    expect(items.name).toMatch(/^inventory-items-\d{4}-\d{2}-\d{2}\.csv$/);
    expect(items.lines[0]).toContain("متوسط التكلفة");
    const itemRow = items.lines.find((l) => l.includes(w.itemCode));
    expect(itemRow, items.text).toBeTruthy();
    expect(itemRow).toContain("أرز النيل 1 كيلو");
    expect(itemRow!.split(",")).toContain("98"); // 100 in stock, 2 sold

    // a cashier (pos.use only) is refused the files his pages refuse him: JSON, no file, nothing of the customer
    const member = await cashier(page, browser, w.companyId);
    const refused = await member.request.get(`/api/sales/export/ar-aging?company=${w.companyId}`);
    expect(refused.status()).toBe(403);
    expect(refused.headers()["content-type"]).toContain("application/json");
    expect(await refused.text()).not.toContain("محمد");
    const refusedStatement = await member.request.get(`/api/sales/export/statement?company=${w.companyId}&customer=${w.customer.id}`);
    expect(refusedStatement.status()).toBe(403);
    const noCost = await member.request.get(`/api/sales/export/summary?company=${w.companyId}&group=profit`);
    expect(noCost.status()).toBe(403);
    expect((await member.request.get(`/api/sales/export/customers?company=${w.companyId}`)).status()).toBe(403);
    expect((await member.request.get(`/api/purchases/export/suppliers?company=${w.companyId}`)).status()).toBe(403);
    // he does see the items list (his till sells them), so he gets that file, but never the cost columns
    const cashierItems = await member.request.get(`/api/inventory/items/export?company=${w.companyId}`);
    expect(cashierItems.status()).toBe(200);
    const cashierText = await cashierItems.text();
    expect(cashierText).toContain(w.itemCode);
    expect(cashierText).not.toMatch(/متوسط التكلفة|آخر تكلفة|3000/);
    await member.context().close();
  });
});
