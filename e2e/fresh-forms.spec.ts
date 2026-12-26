import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { recordAnyway } from "./negative-cash-dialog";
import { hydrated } from "./hydration";
import { closeNotices } from "./notice";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T007 Task 7 (F): the «new» forms that existed before the purchases and HR modules open empty on the next visit after a successful
// create. Next keeps a visited page alive but hidden (cacheComponents / Activity); without FreshForm the form came back holding the
// last record (its lines, its amount, sometimes its buttons blocked) and, for most of them, a NEW request id: a second press saved a
// second record. Every step moves by clicking (the side menu, the hub's cards, the list's «جديد»), never by a typed address after the
// fixture, because a typed address loads a fresh document and would hide the bug. For each form that carries money or stock: save one
// from its list, open «جديد» from the list again ⇒ empty and its button works, save a second ⇒ a new number and the first not doubled.
// The other forms: the emptiness only. DB-backed (CI: local Supabase, E2E_REQUIRE_SUPABASE=1). Written for CI; not run locally (no
// browser or database here).
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
// the stock documents' item picker (its open result list carries the same name, so it is found by its combobox role)
const STOCK_PICKER = "أضف صنفاً بالاسم أو الرمز أو الباركود";
const SALE_PICKER = "أضف صنفاً (الاسم أو الكود أو الباركود)";
const ITEM = "أرز النيل 1 كيلو";

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};
/** A page kept alive but hidden holds the same fields: only the shown one counts. */
const shown = (l: Locator) => l.filter({ visible: true });

type World = { companyId: string; db: SupabaseClient; itemCode: string; customer: { id: string; code: string; name: string } };

/**
 * An owner with a company and a second branch «فرع الخرطوم» (its warehouse comes with it), an item sold at 5,000 with 100 in the main
 * warehouse, and a credit customer (as sales.spec.ts and stock-documents.spec.ts).
 */
async function world(page: Page): Promise<World> {
  const email = testEmail("fresh-owner");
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
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  must(await db.rpc("branch_upsert", { p_company_id: companyId, p_branch: { code: "KH", name_ar: "فرع الخرطوم" } }), "branch_upsert");
  const whs = must(await db.from("warehouses").select("code").eq("company_id", companyId).eq("kind", "normal").order("created_at"), "warehouses") as { code: string }[];
  const main = whs.find((x) => x.code !== "KH")!;
  const unit = must(await db.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await db.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  const itemCode = `FRS${stamp().slice(-6)}`;
  must(await db.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code: itemCode, name_ar: ITEM, kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
  } }), "item_upsert");
  must(await db.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [{ warehouse_code: main.code, item_code: itemCode, unit: "حبة", qty: "100", unit_cost: "3000" }] }), "opening");
  const upserted = must(await db.rpc("customer_upsert", { p_company_id: companyId, p_customer: {
    name: "محمد أحمد", phone: "0912345678", currency: "SDG", credit_limit: 1000000, payment_terms_days: 30,
  } }), "customer_upsert") as { id: string };
  const customer = must(await db.from("customers").select("id,code,name").eq("id", upserted.id).single(), "customer") as { id: string; code: string; name: string };
  return { companyId, db, itemCode, customer };
}

const HUB_TITLE = { "المبيعات": "المبيعات", "المخزون": "المخزون والأصناف", "الحسابات": "الحسابات" } as const;

/**
 * The side menu's area, then a card of its hub (the hub's own cards, once it is shown: a closing menu can still show its sublinks). It
 * returns once the hub is gone: until the card's page commits, the hub is still shown, and the sales hub lists the recent invoices under the
 * same links as «الفواتير». A click that took its link from the hub then waits for ever: Next hides the page it leaves without detaching it,
 * and Playwright looks its locator up again only when the element is detached.
 */
async function openHub(page: Page, area: keyof typeof HUB_TITLE, card: string) {
  // the note of what was done crosses to the next page for a few seconds (T014-2): closed here, so what is found later is the form's own or new
  await closeNotices(page);
  const menu = page.getByRole("button", { name: "افتح القائمة" });
  if (await menu.isVisible()) await menu.click();
  await page.getByRole("navigation").getByRole("link", { name: area, exact: true }).filter({ visible: true }).first().click();
  const title = HUB_TITLE[area];
  const hub = page.getByRole("heading", { name: title, exact: true, level: 1 });
  // a form left with unsaved edits asks first (LeaveGuard): the steps that leave a draft on purpose answer «غادر دون حفظ»
  const leave = page.getByRole("dialog", { name: "هل تغادر دون حفظ؟" });
  await expect(hub.or(leave)).toBeVisible({ timeout: 20_000 });
  if (await leave.isVisible()) await leave.getByRole("button", { name: "غادر دون حفظ" }).click();
  await expect(hub).toBeVisible({ timeout: 20_000 });
  await page.getByRole("main").getByRole("navigation", { name: title, exact: true }).getByRole("link", { name: new RegExp(`^${card}`) }).first().click();
  await expect(hub).toBeHidden({ timeout: 20_000 });
}

/** The list's «جديد» link (the page header's; an empty list shows the same link in its empty state). */
async function openNew(page: Page, name: string) {
  await shown(page.getByRole("link", { name, exact: true })).first().click();
}

/** The sale form: an item by its code with a quantity. */
async function saleLine(page: Page, code: string, qty: string) {
  const picker = page.getByRole("combobox", { name: SALE_PICKER });
  await expect(picker).toBeEnabled({ timeout: 20_000 });
  await picker.fill(code);
  await picker.press("Enter");
  const q = shown(page.getByLabel(`الكمية ${ITEM}`, { exact: true }));
  await expect(q).toHaveCount(1);
  await q.fill(qty);
}

/** A stock document: an item by its code with a quantity (and, on a receipt for a member who sees cost, its unit cost). */
async function stockLine(page: Page, code: string, qty: string) {
  const picker = page.getByRole("combobox", { name: STOCK_PICKER });
  await expect(picker).toBeEnabled({ timeout: 20_000 });
  await picker.fill(code);
  await picker.press("Enter");
  const q = shown(page.getByLabel(new RegExp(`^الكمية — ${ITEM}`))).last();
  await expect(q).toBeVisible();
  await q.fill(qty);
  const cost = shown(page.getByLabel(new RegExp(`^تكلفة الوحدة — ${ITEM}`)));
  if (await cost.count()) await cost.fill("3000");
}

const numbers = (rows: { number: string | null }[]) => rows.map((r) => r.number);

test.describe("«new» forms open empty after a save (T007 Task 7, database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("sales: a sale, a return, a receipt and a quote each reopen empty and a second one gets its own number; a new customer's form reopens empty", async ({ page }) => {
    test.setTimeout(360_000);
    const w = await world(page);

    // 1. a credit sale of 2 from «فاتورة جديدة»
    await openHub(page, "المبيعات", "فاتورة جديدة");
    await pickOption(selectField(page, "العميل"), w.customer.code, w.customer.name);
    await saleLine(page, w.itemCode, "2");
    await expect(shown(page.getByTestId("sale-total"))).toContainText("10,000");
    await page.getByRole("combobox", { name: "طريقة الدفع" }).selectOption("credit");
    await expect(shown(page.getByTestId("sale-remaining"))).toHaveText("المدفوع يساوي الإجمالي");
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}/, { timeout: 20_000 });
    // «فاتورة جديدة» again: no line of the last sale, and «اعتمد البيع» works (it reopened with the lines and the button blocked)
    await openHub(page, "المبيعات", "فاتورة جديدة");
    await expect(page.getByRole("combobox", { name: SALE_PICKER })).toBeEnabled({ timeout: 20_000 });
    await expect(shown(page.getByLabel(`الكمية ${ITEM}`, { exact: true }))).toHaveCount(0);
    await expect(page.getByRole("button", { name: "اعتمد البيع" })).toBeEnabled();
    // a second sale, cash this time (the cash customer, paid in cash: the form's defaults)
    await saleLine(page, w.itemCode, "2");
    await expect(shown(page.getByTestId("sale-total"))).toContainText("10,000");
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}/, { timeout: 20_000 });
    const cashInvoiceId = page.url().split("?")[0].split("/").pop()!;
    const invoices = must(await w.db.from("sales_invoices").select("id,number,status").eq("company_id", w.companyId), "invoices") as { id: string; number: string; status: string }[];
    expect(invoices.map((i) => i.status)).toEqual(["posted", "posted"]);
    expect(new Set(numbers(invoices)).size).toBe(2);
    const cashNumber = invoices.find((i) => i.id === cashInvoiceId)!.number;

    // 2. a return of 1 from the cash invoice; the same invoice's return page opened again from the list is empty, a second return of 1
    await page.getByRole("link", { name: "مرتجع من هذه الفاتورة" }).click();
    await shown(page.getByLabel(`الكمية المرتجعة ${ITEM}`)).fill("1");
    await shown(page.getByLabel("طريقة رد المبلغ")).selectOption("cash");
    await page.getByRole("button", { name: "سجّل المرتجع" }).click();
    await expect(page).toHaveURL(/\/sales\/returns\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    await openHub(page, "المبيعات", "الفواتير");
    await shown(page.getByRole("link", { name: cashNumber })).first().click();
    await shown(page.getByRole("link", { name: "مرتجع من هذه الفاتورة" })).click();
    await expect(shown(page.getByLabel(`الكمية المرتجعة ${ITEM}`))).toHaveValue("", { timeout: 20_000 });
    await expect(page.getByRole("button", { name: "سجّل المرتجع" })).toBeEnabled();
    await shown(page.getByLabel(`الكمية المرتجعة ${ITEM}`)).fill("1");
    await shown(page.getByLabel("طريقة رد المبلغ")).selectOption("cash");
    await page.getByRole("button", { name: "سجّل المرتجع" }).click();
    await expect(page).toHaveURL(/\/sales\/returns\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const returns = must(await w.db.from("sales_returns").select("number").eq("company_id", w.companyId), "returns") as { number: string }[];
    expect(returns).toHaveLength(2);
    expect(new Set(numbers(returns)).size).toBe(2);

    // 3. «تحصيل من عميل»: 1,000 from the credit customer; opened again, no old «سُجّل التحصيل» and no amount; a second receipt of 2,000
    await openHub(page, "المبيعات", "تحصيل من عميل");
    const amount = () => shown(page.getByLabel("المبلغ (SDG)", { exact: true }));
    await amount().fill("1000");
    await page.getByRole("button", { name: "سجّل التحصيل" }).click();
    await expect(shown(page.getByText(/سُجّل التحصيل/))).toBeVisible({ timeout: 20_000 });
    await openHub(page, "المبيعات", "تحصيل من عميل");
    await expect(page.getByRole("button", { name: "سجّل التحصيل" })).toBeEnabled({ timeout: 20_000 });
    await expect(shown(page.getByText(/سُجّل التحصيل/))).toHaveCount(0);
    await expect(amount()).toHaveValue("");
    await amount().fill("2000");
    await page.getByRole("button", { name: "سجّل التحصيل" }).click();
    await expect(shown(page.getByText(/سُجّل التحصيل/))).toBeVisible({ timeout: 20_000 });
    const receipts = must(await w.db.from("vouchers").select("number,amount").eq("company_id", w.companyId).eq("type", "receipt").eq("party_id", w.customer.id).eq("status", "posted"), "receipts") as { number: string; amount: number }[];
    expect(receipts).toHaveLength(2);
    expect(new Set(numbers(receipts)).size).toBe(2);
    expect(receipts.map((r) => Number(r.amount)).sort((a, b) => a - b)).toEqual([1000, 2000]);

    // 4. a quote from «عرض سعر جديد»; the list's «عرض سعر جديد» again opens empty; a second quote gets its own number
    await openHub(page, "المبيعات", "عروض الأسعار");
    await openNew(page, "عرض سعر جديد");
    await pickOption(selectField(page, "العميل"), w.customer.code, w.customer.name);
    await saleLine(page, w.itemCode, "2");
    await page.getByRole("button", { name: "احفظ العرض" }).click();
    await expect(page).toHaveURL(/\/sales\/quotes\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    await openHub(page, "المبيعات", "عروض الأسعار");
    await openNew(page, "عرض سعر جديد");
    await expect(page.getByRole("combobox", { name: SALE_PICKER })).toBeEnabled({ timeout: 20_000 });
    await expect(shown(page.getByLabel(`الكمية ${ITEM}`, { exact: true }))).toHaveCount(0);
    await expect(page.getByRole("button", { name: "احفظ العرض" })).toBeEnabled();
    await saleLine(page, w.itemCode, "1");
    await page.getByRole("button", { name: "احفظ العرض" }).click();
    await expect(page).toHaveURL(/\/sales\/quotes\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const quotes = must(await w.db.from("sales_quotes").select("number").eq("company_id", w.companyId), "quotes") as { number: string }[];
    expect(quotes).toHaveLength(2);
    expect(new Set(numbers(quotes)).size).toBe(2);

    // 5. a new customer, then «أضف عميلاً» again: empty (no request id: a second press made a second customer with the same name)
    await openHub(page, "المبيعات", "العملاء");
    await openNew(page, "أضف عميلاً");
    await shown(page.getByLabel("اسم العميل", { exact: true })).fill("سعاد علي");
    await shown(page.getByLabel("رقم الهاتف", { exact: true })).fill("0912 345 679");
    await page.getByRole("button", { name: "احفظ العميل" }).click();
    await expect(page).toHaveURL(/\/sales\/customers\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    await openHub(page, "المبيعات", "العملاء");
    await openNew(page, "أضف عميلاً");
    await expect(page).toHaveURL(/\/sales\/customers\/new$/, { timeout: 20_000 });
    await expect(shown(page.getByLabel("اسم العميل", { exact: true }))).toHaveValue("");
    await expect(shown(page.getByLabel("رقم الهاتف", { exact: true }))).toHaveValue("");
    await expect(page.getByRole("button", { name: "احفظ العميل" })).toBeEnabled();
  });

  test("accounting: a journal entry and a cash voucher each reopen empty and a second one gets its own number", async ({ page }) => {
    test.setTimeout(240_000);
    const w = await world(page);

    // 1. «قيد جديد»: rent 600,000 against the main box, posted
    const postJournal = async (amountText: string) => {
      // R42: a new entry starts on the main branch when the shell shows «all branches» (the fixture's second branch, code «KH», sorts
      // before «MAIN»: the entry started there and the main box was refused as another branch's box, cash_box_branch)
      await expect(page.getByRole("main").getByRole("combobox", { name: "الفرع", exact: true })).toHaveValue("الفرع الرئيسي", { timeout: 20_000 });
      await shown(page.getByLabel("البيان")).fill("إيجار");
      await pickOption(selectField(page, "الحساب — السطر 1"), "5221", "الإيجارات");
      await shown(page.getByLabel("مدين — السطر 1", { exact: true })).fill(amountText);
      await pickOption(selectField(page, "الحساب — السطر 2"), "1111", "الخزينة الرئيسية");
      await shown(page.getByLabel("دائن — السطر 2", { exact: true })).fill(amountText);
      await expect(shown(page.getByText("القيد متوازن"))).toBeVisible();
      await page.getByRole("button", { name: "رحّل القيد" }).click();
      await recordAnyway(page); // out of a box that holds nothing
      await expect(shown(page.getByText(/رُحّل القيد JV-/))).toBeVisible({ timeout: 20_000 });
    };
    await openHub(page, "الحسابات", "القيود اليومية");
    await openNew(page, "قيد جديد");
    await postJournal("600000");
    // «قيد جديد» again: no description, no line, «احفظ كمسودة» works (it reopened with the lines under a new key: a second post doubled it)
    await openHub(page, "الحسابات", "القيود اليومية");
    await openNew(page, "قيد جديد");
    await expect(shown(page.getByLabel("البيان"))).toHaveValue("", { timeout: 20_000 });
    await expect(shown(page.getByLabel("مدين — السطر 1", { exact: true }))).toHaveValue("");
    await expect(shown(page.getByLabel("دائن — السطر 2", { exact: true }))).toHaveValue("");
    await expect(page.getByRole("button", { name: "احفظ كمسودة" })).toBeEnabled();
    await postJournal("250000");
    const journals = must(await w.db.from("journal_entries").select("number").eq("company_id", w.companyId).eq("source_type", "manual").eq("status", "posted"), "journals") as { number: string }[];
    expect(journals).toHaveLength(2);
    expect(new Set(numbers(journals)).size).toBe(2);

    // 2. «سند جديد» (a receipt into the main box against rent): its dialog empties when it closes, so it is already safe; checked the same way
    const postVoucher = async (amountText: string) => {
      await page.getByRole("button", { name: "سند جديد" }).click();
      const dialog = page.getByRole("dialog");
      await expect(dialog.getByLabel(/^المبلغ/)).toHaveValue("");
      await pickOption(selectField(dialog, "الحساب المقابل"), "5221", "الإيجارات");
      await dialog.getByLabel(/^المبلغ/).fill(amountText);
      await expect(dialog.getByRole("button", { name: "رحّل السند" })).toBeEnabled();
      await dialog.getByRole("button", { name: "رحّل السند" }).click();
      await expect(shown(page.getByText(/رُحّل السند/))).toBeVisible({ timeout: 20_000 });
    };
    await openHub(page, "الحسابات", "السندات");
    await postVoucher("1000");
    await openHub(page, "المبيعات", "الفواتير"); // away and back: the page is hidden and shown again
    await openHub(page, "الحسابات", "السندات");
    await postVoucher("2000");
    const vouchers = must(await w.db.from("vouchers").select("number,amount").eq("company_id", w.companyId).eq("type", "receipt").eq("status", "posted").is("party_id", null), "vouchers") as { number: string; amount: number }[];
    expect(vouchers).toHaveLength(2);
    expect(new Set(numbers(vouchers)).size).toBe(2);
  });

  test("inventory: a receipt voucher reopens empty and a second one gets its own number; a new transfer, write-off, count and item reopen empty", async ({ page }) => {
    test.setTimeout(360_000);
    const w = await world(page);

    // 1. «إذن إضافة جديد»: 5 received, saved as a draft; again: no line (the lines came back under a new key: a second press made a
    // second draft of the same goods); a second voucher gets its own number
    await openHub(page, "المخزون", "أذون الإضافة");
    await openNew(page, "إذن إضافة جديد");
    await stockLine(page, w.itemCode, "5");
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(page).toHaveURL(/\/inventory\/receipt-vouchers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await openHub(page, "المخزون", "أذون الإضافة");
    await openNew(page, "إذن إضافة جديد");
    await expect(page.getByRole("combobox", { name: STOCK_PICKER })).toBeEnabled({ timeout: 20_000 });
    await expect(shown(page.getByLabel(new RegExp(`^الكمية — ${ITEM}`)))).toHaveCount(0);
    await stockLine(page, w.itemCode, "7");
    await expect(page.getByRole("button", { name: "احفظ المسودة" })).toBeEnabled();
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(page).toHaveURL(/\/inventory\/receipt-vouchers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    const vouchers = must(await w.db.from("stock_vouchers").select("number").eq("company_id", w.companyId).eq("direction", "receipt"), "stock vouchers") as { number: string }[];
    expect(vouchers).toHaveLength(2);
    expect(new Set(numbers(vouchers)).size).toBe(2);

    // 2. «تحويل جديد» to Khartoum, saved; again: no line
    await openHub(page, "المخزون", "التحويلات");
    await openNew(page, "تحويل جديد");
    const to = selectField(page, "إلى مخزن");
    await hydrated(to);
    await pickOption(to, "فرع الخرطوم");
    await stockLine(page, w.itemCode, "2");
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(page).toHaveURL(/\/inventory\/transfers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await openHub(page, "المخزون", "التحويلات");
    await openNew(page, "تحويل جديد");
    await expect(page.getByRole("combobox", { name: STOCK_PICKER })).toBeEnabled({ timeout: 20_000 });
    await expect(shown(page.getByLabel(new RegExp(`^الكمية — ${ITEM}`)))).toHaveCount(0);

    // 3. «إتلاف جديد», saved; again: no line
    await openHub(page, "المخزون", "الإتلاف");
    await openNew(page, "إتلاف جديد");
    await shown(page.getByLabel("السبب")).selectOption("damaged");
    await stockLine(page, w.itemCode, "1");
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(page).toHaveURL(/\/inventory\/write-offs\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await openHub(page, "المخزون", "الإتلاف");
    await openNew(page, "إتلاف جديد");
    await expect(page.getByRole("combobox", { name: STOCK_PICKER })).toBeEnabled({ timeout: 20_000 });
    await expect(shown(page.getByLabel(new RegExp(`^الكمية — ${ITEM}`)))).toHaveCount(0);

    // 4. «ابدأ جرداً» with a note; again: no note, the whole warehouse, «ابدأ الجرد» works
    await openHub(page, "المخزون", "الجرد");
    await openNew(page, "ابدأ جرداً");
    await shown(page.getByLabel("ملاحظة على المستند")).fill("جرد نهاية الشهر");
    await page.getByRole("button", { name: "ابدأ الجرد" }).click();
    await expect(page).toHaveURL(/\/inventory\/counts\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await openHub(page, "المخزون", "الجرد");
    await openNew(page, "ابدأ جرداً");
    await expect(shown(page.getByLabel("ملاحظة على المستند"))).toHaveValue("", { timeout: 20_000 });
    await expect(page.getByRole("radio", { name: "كل أصناف المخزن" })).toBeChecked();
    await expect(page.getByRole("button", { name: "ابدأ الجرد" })).toBeEnabled();

    // 5. «صنف جديد», saved; again: no code, no name (no request id: a second press made a second item, or was refused on the code)
    await openHub(page, "المخزون", "الأصناف");
    await openNew(page, "صنف جديد");
    await shown(page.getByLabel("الرمز", { exact: true })).fill(`NEW${stamp().slice(-6)}`);
    await shown(page.getByLabel("الاسم بالعربية")).fill("سكر النيل");
    await shown(page.getByLabel("الوحدة الأساسية")).selectOption({ label: "حبة" });
    await page.getByRole("button", { name: "احفظ الصنف" }).click();
    await expect(page).toHaveURL(/\/inventory\/items\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await openHub(page, "المخزون", "الأصناف");
    await openNew(page, "صنف جديد");
    await expect(page).toHaveURL(/\/inventory\/items\/new/, { timeout: 20_000 });
    await expect(shown(page.getByLabel("الرمز", { exact: true }))).toHaveValue("");
    await expect(shown(page.getByLabel("الاسم بالعربية"))).toHaveValue("");
    await expect(page.getByRole("button", { name: "احفظ الصنف" })).toBeEnabled();
  });

  // Fix round 1. The page is kept alive, so a link that changes only the address's search part (?customer=B after A) reuses the form:
  // it showed A and recorded B's sale or payment for A. The pages now key the form on what the address names. A draft left unsaved
  // is still kept (the sale offers it back), and a refused save keeps what was typed.
  test("a customer named by the address: «فاتورة جديدة لهذا العميل» and «تحصيل» open on that customer after another one; a draft left and a refused save keep their values", async ({ page }) => {
    test.setTimeout(360_000);
    const w = await world(page);
    const b = must(await w.db.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: {
      name: "سلمى عثمان", phone: "0911111112", currency: "SDG", credit_limit: 1000000, payment_terms_days: 30,
    } }), "customer B") as { id: string };
    const B = must(await w.db.from("customers").select("id,code,name").eq("id", b.id).single(), "customer B") as { id: string; code: string; name: string };
    const A = w.customer;
    const creditSale = async (qty: string) => {
      await saleLine(page, w.itemCode, qty);
      await page.getByRole("combobox", { name: "طريقة الدفع" }).selectOption("credit");
      await expect(shown(page.getByTestId("sale-remaining"))).toHaveText("المدفوع يساوي الإجمالي");
      await page.getByRole("button", { name: "اعتمد البيع" }).click();
      await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}/, { timeout: 20_000 });
    };

    // 1. A owes: a credit sale from «فاتورة جديدة» (no customer in the address)
    await openHub(page, "المبيعات", "فاتورة جديدة");
    await pickOption(selectField(page, "العميل"), A.code, A.name);
    await creditSale("2");

    // 2. a sale for A left half-filled, then B's own «فاتورة جديدة لهذا العميل» (/sales/new?customer=B on the kept-alive page): B is
    // chosen, never A, and A's unsaved sale is offered back
    await openHub(page, "المبيعات", "فاتورة جديدة");
    await pickOption(selectField(page, "العميل"), A.code, A.name);
    await saleLine(page, w.itemCode, "3");
    await openHub(page, "المبيعات", "العملاء");
    await shown(page.getByRole("link", { name: B.name })).first().click();
    await expect(page.getByRole("heading", { level: 1, name: B.name })).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: "فاتورة جديدة لهذا العميل" }).click();
    await expect(page).toHaveURL(new RegExp(`/sales/new\\?customer=${B.id}`), { timeout: 20_000 });
    await expect(selectField(page, "العميل")).toHaveValue(new RegExp(B.name), { timeout: 20_000 });
    await expect(page.getByRole("button", { name: "أكمل ما كتبت" })).toBeVisible();
    await expect(shown(page.getByLabel(`الكمية ${ITEM}`, { exact: true }))).toHaveCount(0);
    await page.getByRole("button", { name: "ابدأ من جديد" }).click();
    await creditSale("1"); // B owes now
    const invoices = must(await w.db.from("sales_invoices").select("customer_id,status").eq("company_id", w.companyId).eq("status", "posted"), "invoices") as { customer_id: string }[];
    expect(invoices.map((i) => i.customer_id).sort()).toEqual([A.id, B.id].sort());

    // 3. «تحصيل من عميل» with A chosen and an amount typed, left; B's «تحصيل» from «الديون» (/sales/collect?customer=B): B, no amount
    await openHub(page, "المبيعات", "تحصيل من عميل");
    await pickOption(selectField(page, "العميل"), A.code, new RegExp(A.name));
    await shown(page.getByLabel("المبلغ (SDG)", { exact: true })).fill("500");
    await openHub(page, "المبيعات", "الديون");
    await page.getByTestId(`debt-${B.code}`).getByRole("link", { name: "تحصيل" }).click();
    await expect(page).toHaveURL(new RegExp(`/sales/collect\\?.*customer=${B.id}`), { timeout: 20_000 });
    await expect(selectField(page, "العميل")).toHaveValue(new RegExp(B.name), { timeout: 20_000 });
    await expect(shown(page.getByLabel("المبلغ (SDG)", { exact: true }))).toHaveValue("");

    // 4. a new quote left half-filled and opened again WITHOUT saving keeps its line (a draft in progress is never thrown away)
    await openHub(page, "المبيعات", "عروض الأسعار");
    await openNew(page, "عرض سعر جديد");
    await saleLine(page, w.itemCode, "3");
    await openHub(page, "المبيعات", "العملاء");
    await openHub(page, "المبيعات", "عروض الأسعار");
    await openNew(page, "عرض سعر جديد");
    await expect(shown(page.getByLabel(`الكمية ${ITEM}`, { exact: true }))).toHaveValue(/^3(\.0+)?$/, { timeout: 20_000 });

    // 5. a refused save keeps what was typed: a new customer with A's code is refused on the code, the name stays, the button works
    await openHub(page, "المبيعات", "العملاء");
    await openNew(page, "أضف عميلاً");
    await shown(page.getByLabel("اسم العميل", { exact: true })).fill("عميل برمز مكرر");
    await shown(page.getByLabel("الرمز", { exact: true })).fill(A.code);
    await page.getByRole("button", { name: "احفظ العميل" }).click();
    await expect(shown(page.getByText("هذا الرمز مستخدم لعميل آخر — اختر رمزاً غيره"))).toBeVisible({ timeout: 20_000 });
    await expect(page).toHaveURL(/\/sales\/customers\/new$/);
    await expect(shown(page.getByLabel("اسم العميل", { exact: true }))).toHaveValue("عميل برمز مكرر");
    await expect(page.getByRole("button", { name: "احفظ العميل" })).toBeEnabled();
  });
});
