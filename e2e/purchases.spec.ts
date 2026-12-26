import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { recordAnyway } from "./negative-cash-dialog";
import { notices } from "./notice";
import { surplusDialog } from "./surplus-dialog";
import { SUPABASE_URL, dbSkipReason, probeSupabase, joinByInvite } from "./support";

// Purchases (T005 Task 11) against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips). The user's
// chain (owner rule: from the dashboard or the menu, never a typed address): «اشتريت بضاعة» with a new supplier, a USD invoice with
// costs in pounds, the sale price suggestion edited, «علينا للموردين», a payment with a Bankak image, the statement at zero. Then the
// failure modes of the plan's Review Focus: a return of a batch the sales took part of, two presses on «رحّل», a branch manager without
// the cost view, and shortages to an order sent on WhatsApp. Written for CI; not run locally (no browser or database here).
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
const PICKER = "ابحث عن صنف أو امسح الباركود";
// a 1x1 PNG: the Bankak receipt image
const PNG = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==", "base64");

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

type World = { companyId: string; owner: SupabaseClient; branchId: string; warehouseId: string; unitId: string; listId: string; item: { id: string; code: string; name: string } };

/** An owner with a company, a stock item priced 5,000, and a dollar rate of 2,600. */
async function world(page: Page): Promise<World> {
  const email = testEmail("pur-owner");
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
  const wh = must(await owner.from("warehouses").select("id,branch_id").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { id: string; branch_id: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  must(await owner.rpc("exchange_rate_set", { p_company_id: companyId, p_currency: "USD", p_rate: 2600 }), "rate");
  const item = await makeItem({ companyId, owner, unitId: unit.id, listId: list.id }, "زيت الصافي 1 لتر");
  return { companyId, owner, branchId: wh.branch_id, warehouseId: wh.id, unitId: unit.id, listId: list.id, item };
}

async function makeItem(w: Pick<World, "companyId" | "owner" | "unitId" | "listId">, name: string, extra: Record<string, unknown> = {}) {
  const code = `PUR${stamp().slice(-7)}`;
  const r = must(await w.owner.rpc("item_upsert", { p_company_id: w.companyId, p_item: {
    code, name_ar: name, kind: "stock", base_unit_id: w.unitId, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: w.unitId, factor: 1 }], prices: [{ price_list_id: w.listId, unit_id: w.unitId, price: 5000 }], ...extra,
  } }), "item_upsert") as { id: string };
  return { id: r.id, code, name };
}

async function supplier(w: World, name: string, currency: "SDG" | "USD" = "SDG", phone = "0912345678") {
  return must(await w.owner.rpc("supplier_upsert", { p_company_id: w.companyId, p_supplier: { name, currency, phone } }), "supplier_upsert") as { id: string };
}

/** A posted purchase invoice made through the RPCs (a fixture, not the subject of the test). */
async function postedInvoice(w: World, supplierId: string, lines: Record<string, unknown>[]) {
  const draft = must(await w.owner.rpc("purchase_invoice_save_draft", { p_company_id: w.companyId, p_invoice: {
    request_id: crypto.randomUUID(), warehouse_id: w.warehouseId, supplier_id: supplierId, lines,
  } }), "purchase draft") as { id: string };
  must(await w.owner.rpc("purchase_invoice_post", { p_company_id: w.companyId, p_invoice_id: draft.id, p_request_id: crypto.randomUUID() }), "purchase post");
  return draft.id;
}

/** The side menu's area, then a card of its hub (no typed address: the owner's navigation rule). */
async function openSection(page: Page, card: string) {
  await page.getByRole("navigation").getByRole("link", { name: "المشتريات", exact: true }).filter({ visible: true }).first().click();
  // the hub's own cards (not the side menu's sublink, which a closing menu can still show for a moment)
  await expect(page.getByRole("heading", { name: "المشتريات", exact: true, level: 1 })).toBeVisible({ timeout: 20_000 });
  await page.getByRole("main").getByRole("navigation", { name: "المشتريات", exact: true }).getByRole("link", { name: new RegExp(`^${card}`) }).first().click();
}

async function chooseSupplier(page: Page, name: string) {
  const box = page.getByRole("combobox", { name: "المورد" });
  await box.click();
  await box.fill(name);
  await page.getByRole("option", { name: new RegExp(name) }).first().click();
}

async function addItem(page: Page, code: string, name: string, qty: string, price: string) {
  const picker = page.getByRole("combobox", { name: PICKER });
  await picker.fill(code);
  await picker.press("Enter");
  await expect(page.getByLabel(`كمية ${name}`)).toBeVisible({ timeout: 20_000 });
  await page.getByLabel(`كمية ${name}`).fill(qty);
  await page.getByLabel(`سعر شراء ${name}`).fill(price);
}

/** A member the owner invites with a role on the main branch, signed up and accepted in a context of his own. */
async function memberOf(owner: Page, browser: Browser, companyId: string, role: string): Promise<Page> {
  const email = testEmail(role);
  await owner.goto(`/${companyId}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption(role);
  await owner.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await owner.getByRole("button", { name: "أرسل الدعوة" }).click();
  const link = await owner.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const page = await (await browser.newContext()).newPage();
  await joinByInvite(page, link, PASSWORD);
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return page;
}

test.describe("purchases", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the owner's chain: a purchase with a new supplier, a USD invoice with pound costs, the price, what we owe, a paid supplier, a zero statement", async ({ page }) => {
    test.setTimeout(240_000);
    const w = await world(page);

    // 1. «اشتريت بضاعة» from the dashboard, with a supplier added in the screen
    await page.getByRole("link", { name: "اشتريت بضاعة" }).click();
    await expect(page.getByRole("heading", { name: "اشتريت بضاعة" })).toBeVisible();
    await page.getByRole("button", { name: "مورد جديد" }).click();
    const dialog = page.getByRole("dialog", { name: "مورد جديد" });
    await dialog.getByLabel("الاسم").fill("مورد النيل");
    await dialog.getByLabel("الهاتف").fill("0912345678");
    await dialog.getByRole("button", { name: "أضف واختره" }).click();
    await expect(dialog).toHaveCount(0);
    // «أضف واختره»: the new supplier is the purchase's supplier (final fix wave: said here, not only by a disabled «سجّل الشراء» later)
    await expect(page.getByRole("combobox", { name: "المورد" })).toHaveValue("مورد النيل", { timeout: 20_000 });
    await addItem(page, w.item.code, w.item.name, "10", "3000");
    await page.getByRole("radio", { name: "آجل (على حساب المورد)" }).check();
    await expect(page.getByTestId("purchase-total")).toContainText("30,000");
    await page.getByRole("button", { name: "سجّل الشراء" }).click();
    await expect(page.getByTestId("purchase-posted")).toContainText("سُجّلت فاتورة المشتريات", { timeout: 20_000 });

    // 2. the sale price after the purchase: cost before / now, changed here (the owner holds items and prices)
    const row = page.getByTestId(`suggest-${w.item.id}`);
    await expect(row).toBeVisible();
    await row.getByLabel(`سعر بيع جديد لـ ${w.item.name} — حبة`).fill("5500");
    await row.getByRole("button", { name: "احفظ السعر" }).click();
    await expect(row.getByText("حُفظ السعر.")).toBeVisible({ timeout: 20_000 });
    const price = must(await w.owner.from("item_prices").select("price").eq("company_id", w.companyId).eq("item_id", w.item.id).single(), "price") as { price: number };
    expect(Number(price.price)).toBe(5500);

    // 3. a full invoice of a USD supplier with transport paid in pounds: 10 x 10 USD @ 2,600 + 26,000 SDG => 28,600 a unit (pin_04)
    await supplier(w, "Gulf Trading", "USD", "+971501234567");
    await page.goto(`/${w.companyId}`);
    await openSection(page, "فواتير المشتريات");
    await page.getByRole("link", { name: "فاتورة جديدة" }).click();
    await chooseSupplier(page, "Gulf Trading");
    await page.getByLabel("رقم فاتورة المورد").fill(`GT-${stamp().slice(-5)}`);
    await addItem(page, w.item.code, w.item.name, "10", "10");
    await page.getByRole("button", { name: "أضف مصروفاً" }).click();
    await page.getByLabel("البيان").fill("نقل من بورتسودان");
    await page.getByLabel("المبلغ (جنيه)").fill("26000");
    await expect(page.getByTestId("extra-shares")).toContainText("26,000");
    await page.getByRole("radio", { name: "آجل (على حساب المورد)" }).check();
    await page.getByRole("button", { name: "رحّل الفاتورة" }).click();
    await recordAnyway(page); // the transport leaves the main box, which does not hold it
    await expect(page.getByTestId("purchase-posted")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: "افتح الفاتورة" }).click();
    await expect(page.getByTestId("pinv-total")).toContainText("100");
    await expect(page.getByRole("cell", { name: /28,600/ })).toBeVisible();

    // 4. «علينا للموردين»: both suppliers, each in his currency
    await page.goto(`/${w.companyId}`);
    await openSection(page, "علينا للموردين");
    await expect(page.getByTestId("payables-total-SDG")).toContainText("30,000");
    await expect(page.getByTestId("payables-total-USD")).toContainText("100");

    // 5. pay «مورد النيل» in full with the Bankak image; then he is owed nothing
    await page.getByRole("link", { name: "سدّد مورد النيل" }).click();
    await expect(page.getByRole("combobox", { name: "المورد" })).toHaveValue(/مورد النيل/);
    await page.getByLabel(/^المبلغ/).fill("30000");
    await page.getByLabel("رقم العملية أو الإيصال").fill("BK-778899");
    await page.getByLabel(/صورة الإيصال/).setInputFiles({ name: "bankak.png", mimeType: "image/png", buffer: PNG });
    await expect(page.getByTestId("payment-image")).toContainText("bankak.png", { timeout: 20_000 });
    await page.getByRole("button", { name: "سدّد", exact: true }).click();
    await recordAnyway(page); // the box is empty
    await expect(page.getByTestId("payment-done")).toContainText("سُجّل السداد", { timeout: 20_000 });
    await notices(page, "success").getByRole("link", { name: /^PAY-/ }).click(); // the note names its document by its number (T014-2 fix 1)
    await expect(page.getByTestId("payment-amount")).toContainText("30,000");
    await expect(page.getByRole("button", { name: "افتح صورة الإيصال" })).toBeVisible();

    // 6. his statement from his card: the balance is zero
    await page.getByRole("link", { name: "مورد النيل" }).click();
    await page.getByRole("link", { name: "كشف الحساب" }).click();
    await expect(page.getByTestId("statement-closing")).toHaveText(/^0/);

    // 7. the payment was a mistake: cancelled from its own page, with a reason; he is owed the 30,000 again
    const paid = must(await w.owner.from("vouchers").select("id").eq("company_id", w.companyId).eq("reference", "BK-778899").single(), "payment") as { id: string };
    await page.goto(`/${w.companyId}/purchases/payments/${paid.id}`);
    await clickHydrated(page.getByRole("button", { name: "ألغِ السداد" }));
    const ask = page.getByRole("dialog", { name: "إلغاء السداد" });
    await expect(ask.getByRole("button", { name: "ألغِ السداد" })).toBeDisabled();
    await ask.getByRole("button", { name: "تراجع" }).last().click();
    await expect(ask).toHaveCount(0);
    await page.getByRole("button", { name: "ألغِ السداد" }).click();
    await ask.getByLabel("سبب الإلغاء").fill("سداد مكرر");
    await ask.getByRole("button", { name: "ألغِ السداد" }).click();
    await expect(page.getByTestId("payment-cancel-reason")).toHaveText("أُلغي هذا السداد: سداد مكرر", { timeout: 20_000 });
    await expect(page.getByRole("button", { name: "ألغِ السداد" })).toHaveCount(0);
    await page.goto(`/${w.companyId}/purchases/payables`);
    await expect(page.getByTestId("payables-total-SDG")).toContainText("30,000");
  });

  test("a payment above the debt: «ارجع» records nothing, a yes leaves the surplus on his account; «مقدّم على حسابه» is not asked (T014-3)", async ({ page }) => {
    test.setTimeout(180_000);
    const w = await world(page);
    const sup = await supplier(w, "مورد الزيادة");
    await postedInvoice(w, sup.id, [{ item_id: w.item.id, unit_id: w.unitId, qty: 1, unit_cost: 1000 }]);
    const posted = async () => (must(await w.owner.from("vouchers").select("amount").eq("company_id", w.companyId).eq("party_id", sup.id).eq("status", "posted").order("created_at"), "vouchers") as { amount: number }[]).map((v) => Number(v.amount));
    const closing = async () => Number((must(await w.owner.rpc("supplier_statement", { p_company_id: w.companyId, p_supplier_id: sup.id }), "statement") as { closing_balance: number }).closing_balance);
    await page.goto(`/${w.companyId}/purchases/payments/new?supplier=${sup.id}`);
    await page.getByLabel(/^المبلغ/).fill("9000");
    const pay = page.getByRole("button", { name: "سدّد", exact: true });
    await clickHydrated(pay);
    const dialog = surplusDialog(page);
    await expect(dialog.getByTestId("surplus-question")).toHaveText("الزيادة 8,000 ج.س دفعة مقدمة؟", { timeout: 20_000 });
    await dialog.getByRole("button", { name: "ارجع" }).last().click();
    await expect(page.getByText("لم يُسجَّل شيء: المبلغ أكبر مما علينا للمورد", { exact: false })).toBeVisible();
    expect(await posted()).toEqual([]);
    await pay.click();
    await dialog.getByRole("button", { name: "نعم، دفعة مقدمة" }).click();
    await recordAnyway(page); // then the box, which is empty
    await expect(page.getByTestId("payment-done")).toContainText("ومنه 8,000 ج.س على حساب المورد دون ربطها بفاتورة", { timeout: 20_000 });
    expect([await posted(), await closing()]).toEqual([[9000], -8000]);
    // an advance on his account is the yes itself: only the box is asked about
    await page.getByLabel(/^المبلغ/).fill("500");
    await page.getByRole("radio", { name: "مقدّم على حسابه" }).check();
    await pay.click();
    await recordAnyway(page);
    await expect.poll(posted, { timeout: 20_000 }).toEqual([9000, 500]);
    expect(await closing()).toBe(-8500);
  });

  test("a return of a batch the sales took part of is refused with the batch's figures and the item's page (Review Focus 3)", async ({ page }) => {
    test.setTimeout(180_000);
    const w = await world(page);
    const tracked = await makeItem(w, "حليب نيدو 400 جرام", { track_batches: true });
    const sup = await supplier(w, "شركة الألبان");
    const invoiceId = await postedInvoice(w, sup.id, [{ item_id: tracked.id, unit_id: w.unitId, qty: 10, unit_cost: 3000, batch_no: "B-77", expiry_date: "2030-01-31" }]);
    // a sale takes 4 of the batch (the sale form's payload). No batch_id: sales_invoice_post allocates a batch item's lines itself by FEFO
    // (private.allocate_fefo, 20270112000006_pos_server.sql), so it takes the only batch, B-77
    const iu = must(await w.owner.from("item_units").select("id").eq("company_id", w.companyId).eq("item_id", tracked.id).single(), "item unit") as { id: string };
    const sale = must(await w.owner.rpc("sales_invoice_save_draft", { p_company_id: w.companyId, p_invoice: {
      request_id: crypto.randomUUID(), warehouse_id: w.warehouseId, lines: [{ item_id: tracked.id, item_unit_id: iu.id, qty: 4, unit_price: 5000 }],
      payments: [{ method: "cash", amount: 20000, currency: "SDG" }],
    } }), "sale draft") as { id: string };
    must(await w.owner.rpc("sales_invoice_post", { p_company_id: w.companyId, p_invoice_id: sale.id }), "sale post");

    await page.goto(`/${w.companyId}`);
    await openSection(page, "فواتير المشتريات");
    // the list's own table, once the list is shown (the hub also lists recent invoices under the same name)
    await expect(page.getByRole("heading", { name: "فواتير المشتريات", exact: true, level: 1 })).toBeVisible({ timeout: 20_000 });
    await page.getByRole("main").getByRole("table", { name: "فواتير المشتريات" }).getByRole("link", { name: /^PUR-/ }).first().click();
    await expect(page).toHaveURL(new RegExp(`/purchases/invoices/${invoiceId}$`));
    await page.getByRole("link", { name: "أرجع بضاعة" }).click();
    await page.getByLabel(`كمية ${tracked.name} المرتجعة`).fill("10");
    await page.getByRole("button", { name: "سجّل المرتجع" }).click();
    const confirm = page.getByRole("dialog", { name: "تسجيل مرتجع البضاعة" });
    await expect(confirm).toContainText("لا يمكن التراجع عنه");
    await confirm.getByRole("button", { name: "نعم، سجّل" }).click();
    const error = page.getByTestId("purchase-error");
    // the whole sentence with both figures (final fix wave: "6" alone also matched other numbers on the page)
    await expect(error).toHaveText(`تشغيلة ${tracked.name} فيها 6 فقط، والمطلوب إرجاعه 10: بيع جزء منها.`, { timeout: 20_000 });
    // the fix: the item's card (its batches and stock), and back (the FixLink label is «افتح بطاقة الصنف», fixLinks.item.label)
    await expect(page.getByRole("link", { name: "افتح بطاقة الصنف" })).toBeVisible();
    // what is left (6) can go back
    await page.getByLabel(`كمية ${tracked.name} المرتجعة`).fill("6");
    await page.getByRole("button", { name: "سجّل المرتجع" }).click();
    await page.getByRole("dialog", { name: "تسجيل مرتجع البضاعة" }).getByRole("button", { name: "نعم، سجّل" }).click();
    await expect(page.getByTestId("return-saved")).toBeVisible({ timeout: 20_000 });
  });

  test("a goods return without an invoice: from the returns list, the supplier, the item and its price; confirmed, then posted", async ({ page }) => {
    test.setTimeout(180_000);
    const w = await world(page);
    const sup = await supplier(w, "مورد بلا فاتورة");
    await postedInvoice(w, sup.id, [{ item_id: w.item.id, unit_id: w.unitId, qty: 5, unit_cost: 2000 }]);
    await page.goto(`/${w.companyId}`);
    await openSection(page, "المرتجعات والإشعارات");
    await page.getByRole("link", { name: "مرتجع بضاعة بلا فاتورة" }).click();
    await chooseSupplier(page, "مورد بلا فاتورة");
    const picker = page.getByRole("combobox", { name: PICKER });
    await picker.fill(w.item.code);
    await picker.press("Enter");
    await page.getByLabel(`كمية ${w.item.name} المرتجعة`).fill("٢");
    await page.getByLabel(`سعر خصم ${w.item.name}`).fill("٢٬٠٠٠");
    await page.getByRole("button", { name: "سجّل المرتجع" }).click();
    const confirm = page.getByRole("dialog", { name: "تسجيل مرتجع البضاعة" });
    await expect(confirm).toContainText("لا يمكن التراجع عنه");
    await confirm.getByRole("button", { name: "نعم، سجّل" }).click();
    await expect(page.getByTestId("return-saved")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByTestId("return-total")).toContainText("4,000");
    // another return without an invoice opens empty and can be recorded (final fix wave 2: old lines, button disabled)
    await openSection(page, "المرتجعات والإشعارات");
    await page.getByRole("link", { name: "مرتجع بضاعة بلا فاتورة" }).filter({ visible: true }).first().click();
    await expect(page.getByRole("combobox", { name: "المورد" })).toHaveValue("", { timeout: 20_000 });
    await expect(page.getByLabel(`كمية ${w.item.name} المرتجعة`).filter({ visible: true })).toHaveCount(0);
    await expect(page.getByRole("button", { name: "سجّل المرتجع" })).toBeEnabled();
  });

  test("two presses on «سجّل الشراء» make one invoice (Review Focus 2)", async ({ page }) => {
    const w = await world(page);
    await supplier(w, "مورد الضغطتين");
    await page.getByRole("link", { name: "اشتريت بضاعة" }).click();
    await chooseSupplier(page, "مورد الضغطتين");
    await addItem(page, w.item.code, w.item.name, "2", "1500");
    await page.getByRole("radio", { name: "آجل (على حساب المورد)" }).check();
    const post = page.getByRole("button", { name: "سجّل الشراء" });
    await post.dblclick();
    await expect(page.getByTestId("purchase-posted")).toBeVisible({ timeout: 20_000 });
    const rows = must(await w.owner.from("purchase_invoices").select("id").eq("company_id", w.companyId).eq("status", "posted"), "invoices") as { id: string }[];
    expect(rows).toHaveLength(1);
  });

  test("a branch manager whose cost view was withdrawn sees «من يستطيع», never a figure (q8, carry 8)", async ({ page, browser }) => {
    const w = await world(page);
    const sup = await supplier(w, "مورد سري");
    await postedInvoice(w, sup.id, [{ item_id: w.item.id, unit_id: w.unitId, qty: 3, unit_cost: 4321 }]);
    must(await w.owner.rpc("role_override_set", { p_company_id: w.companyId, p_role: "branch_manager", p_permission: "inventory.cost.view", p_granted: false }), "override");
    const mgr = await memberOf(page, browser, w.companyId, "branch_manager");
    await expect(mgr.getByRole("link", { name: "اشتريت بضاعة" })).toHaveCount(0);
    await mgr.getByRole("navigation").getByRole("link", { name: "المشتريات", exact: true }).filter({ visible: true }).first().click();
    await expect(mgr.getByRole("note", { name: "أرقام المشتريات محجوبة عنك" })).toContainText("إذن رؤية التكلفة");
    await expect(mgr.getByText("4,321")).toHaveCount(0);
    await expect(mgr.getByRole("link", { name: "فواتير المشتريات" })).toHaveCount(0);
    // the suppliers stay (no cost there): his card shows no balance and no opening
    await mgr.getByRole("link", { name: "الموردون" }).filter({ visible: true }).first().click();
    await expect(mgr.getByRole("link", { name: "مورد سري" })).toBeVisible();
    await expect(mgr.getByRole("columnheader", { name: "علينا له" })).toHaveCount(0);
  });

  test("shortages become an order, sent to the supplier on WhatsApp with a page that shows no price", async ({ page, context }) => {
    test.setTimeout(180_000);
    const w = await world(page);
    const short = await makeItem(w, "سكر كنانة 10 كيلو", { min_stock: 10 });
    const sup = await supplier(w, "كنانة للتوزيع", "SDG", "0912000111");
    // the last supplier of the item: a posted purchase of 2 (below the minimum of 10)
    await postedInvoice(w, sup.id, [{ item_id: short.id, unit_id: w.unitId, qty: 2, unit_cost: 7777 }]);

    // from the dashboard's «أصناف ناقصة» to the report, then «حوّل النقص إلى أوامر شراء»
    await page.goto(`/${w.companyId}`);
    await page.getByTestId("kpi-low-stock").click();
    await expect(page).toHaveURL(/\/inventory\/reports\/low-stock/);
    await page.getByRole("link", { name: "حوّل النقص إلى أوامر شراء" }).click();
    await page.getByRole("button", { name: "أنشئ الأوامر" }).click();
    await expect(page.getByTestId("shortage-orders")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: /^PO-/ }).filter({ visible: true }).first().click();
    await expect(page.getByTestId(`poline-${short.code}`)).toContainText("18"); // min x 2 - balance = 20 - 2
    const [popup] = await Promise.all([context.waitForEvent("page"), page.getByRole("button", { name: "أرسل للمورد على واتساب" }).click()]);
    await expect.poll(() => popup.url(), { timeout: 20_000 }).toMatch(/(?:wa\.me\/|api\.whatsapp\.com\/send\/?\?phone=)249912000111\b/); // wa.me answers with a redirect to api.whatsapp.com (CI is online)
    // the message is the `text` parameter (wa.me's redirect re-encodes its spaces as "+": searchParams reads both forms)
    const shareUrl = (new URL(popup.url()).searchParams.get("text") ?? "").match(/https?:\/\/\S+\/share\/[A-Za-z0-9_-]+/)?.[0];
    expect(shareUrl).toBeTruthy();
    await popup.close();
    await expect(page.getByText("أُرسل").first()).toBeVisible({ timeout: 20_000 });
    const shared = await context.newPage();
    await shared.goto(shareUrl!);
    await expect(shared.getByRole("heading", { name: /أمر شراء PO-/ })).toBeVisible();
    await expect(shared.getByText("سكر كنانة 10 كيلو")).toBeVisible();
    await expect(shared.getByText("7,777")).toHaveCount(0);

    // an order made in its form, then «أمر جديد» again opens empty and its buttons work (final fix wave 2: it reopened with the old
    // lines and both buttons disabled, Next keeping the visited form alive)
    await page.goto(`/${w.companyId}`);
    await openSection(page, "أوامر الشراء");
    await page.getByRole("link", { name: "أمر جديد" }).filter({ visible: true }).first().click();
    await chooseSupplier(page, "كنانة للتوزيع");
    const picker = page.getByRole("combobox", { name: PICKER });
    await picker.fill(short.code);
    await picker.press("Enter");
    await page.getByLabel(`كمية ${short.name}`).filter({ visible: true }).fill("5");
    await page.getByRole("button", { name: "احفظ كمسودة" }).click();
    await expect(page).toHaveURL(/\/purchases\/orders\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    await openSection(page, "أوامر الشراء");
    await page.getByRole("link", { name: "أمر جديد" }).filter({ visible: true }).first().click();
    await expect(page.getByRole("combobox", { name: "المورد" })).toHaveValue("", { timeout: 20_000 });
    await expect(page.getByLabel(`كمية ${short.name}`).filter({ visible: true })).toHaveCount(0);
    await expect(page.getByRole("button", { name: "احفظ كمسودة" })).toBeEnabled();
    await expect(page.getByRole("button", { name: "احفظ وجهّزه للإرسال" })).toBeEnabled();
  });

  test("the customers import: a file with a balance and a stopped branch is checked row by row, then applied once (carry 2)", async ({ page }) => {
    const w = await world(page);
    await page.getByRole("navigation").getByRole("link", { name: "المبيعات", exact: true }).filter({ visible: true }).first().click();
    await page.getByRole("link", { name: "العملاء", exact: true }).filter({ visible: true }).first().click();
    await page.getByRole("link", { name: "استورد من ملف" }).click();
    const csv = "الاسم,الهاتف,الرصيد الافتتاحي\r\nأحمد علي,0911111111,5000\r\nأحمد علي,0911111111,\r\n";
    await page.getByLabel("الملف").setInputFiles({ name: "customers.csv", mimeType: "text/csv", buffer: Buffer.from(csv, "utf8") });
    await expect(page.getByTestId("import-row-2")).toHaveAttribute("data-bad", "true", { timeout: 20_000 });
    await expect(page.getByTestId("import-row-2")).toContainText("مكرر في الملف");
    const ok = "الاسم,الهاتف,الرصيد الافتتاحي\r\nأحمد علي,0911111111,5000\r\nسارة محمد,0922222222,\r\n";
    await page.getByLabel("الملف").setInputFiles({ name: "customers.csv", mimeType: "text/csv", buffer: Buffer.from(ok, "utf8") });
    await page.getByRole("button", { name: "استورد العملاء" }).click();
    await expect(page.getByTestId("import-done")).toContainText("استُورد عميلان", { timeout: 20_000 });
    void w;
  });
});
