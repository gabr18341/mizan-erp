import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { negativeCashDialog, recordAnyway } from "./negative-cash-dialog";
import { expectNotice } from "./notice";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T014-4 against a real database (CI: local stack): «ألغِ الفاتورة» on a posted invoice's page. A cash sale whose money was spent is asked about; a receipt or a
// delivery stands against it until it is undone; a till's sale has no button; a count posted after the sale is warned of.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const [LOCAL, DOMAIN] = (process.env.E2E_EMAIL ?? "e2e@mizan.test").split("@");
let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });
test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));
const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => { if (r.error) throw new Error(`${what}: ${r.error.message}`); return r.data; };

type World = { id: string; db: SupabaseClient; rpc: (name: string, args: object) => Promise<Record<string, unknown> & { id: string }>; wh: { id: string; branch_id: string }; box: string; item: string; customer: string };
/** An owner with a company, an item sold at 5,000 with 100 in stock, and a credit customer. */
async function world(page: Page): Promise<World> {
  const email = `${LOCAL}+e2e-icancel${stamp()}@${DOMAIN}`;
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
  const id = page.url().split("/").pop()!;
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  const rpc: World["rpc"] = async (name, args) => must(await db.rpc(name, { p_company_id: id, ...args }), name) as Awaited<ReturnType<World["rpc"]>>;
  const one = async <T,>(table: string, columns: string, where: Record<string, unknown>) => must(await db.from(table).select(columns).eq("company_id", id).match(where).limit(1).single(), table) as T;
  const wh = await one<{ id: string; code: string; branch_id: string }>("warehouses", "id,code,branch_id", { kind: "normal" });
  const unit = await one<{ id: string }>("units", "id", { name_ar: "حبة" });
  const list = await one<{ id: string }>("price_lists", "id", { is_default: true });
  const box = await one<{ id: string }>("cash_accounts", "id", { currency: "SDG", kind: "cash" });
  const code = `ICN${stamp().slice(-6)}`;
  const item = await rpc("item_upsert", { p_item: { code, name_ar: "أرز النيل", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }] } });
  await rpc("opening_stock_apply", { p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "100", unit_cost: "3000" }] });
  const customer = await rpc("customer_upsert", { p_customer: { name: "محمد أحمد", currency: "SDG", credit_limit: 1000000, payment_terms_days: 30 } });
  return { id, db, rpc, wh, box: box.id, item: item.id, customer: customer.id };
}

/** A posted sale of `qty` at 5,000: in cash, or on the customer's account. */
async function sell(w: World, qty: number, method: "cash" | "credit", extra: object = {}): Promise<{ id: string; number: string }> {
  const draft = await w.rpc("sales_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.wh.id, ...(method === "credit" ? { customer_id: w.customer } : {}),
    lines: [{ item_id: w.item, qty, unit_price: 5000 }], payments: [{ method, amount: 5000 * qty, currency: "SDG" }], ...extra } });
  return await w.rpc("sales_invoice_post", { p_invoice_id: draft.id }) as unknown as { id: string; number: string };
}
const open = (w: World, page: Page, id: string) => page.goto(`/${w.id}/sales/invoices/${id}`);
const button = (page: Page) => page.locator("#main").getByRole("button", { name: "ألغِ الفاتورة", exact: true });
const dialogOf = (page: Page, number: string) => page.getByRole("dialog", { name: `إلغاء الفاتورة \u2068${number.replace(/-/g, "\u2011")}\u2069` }).filter({ visible: true });
const confirm = (dialog: Locator) => dialog.getByRole("button", { name: "ألغِ الفاتورة", exact: true });
const statusOf = async (w: World, id: string) => (must(await w.db.from("sales_invoices").select("status").eq("id", id).single(), "invoice") as { status: string }).status;
const inStock = async (w: World) => Number((must(await w.db.from("stock_balances").select("qty").eq("company_id", w.id).eq("item_id", w.item).single(), "balance") as { qty: number }).qty);

test("a cash sale whose money was spent: a reason, the balance asked about, «ارجع» leaves it, «سجّل رغم ذلك» cancels it once", async ({ page }) => {
  test.setTimeout(180_000);
  const w = await world(page);
  const sale = await sell(w, 2, "cash");
  const expense = must(await w.db.from("accounts").select("id").eq("company_id", w.id).eq("code", "5222").single(), "account") as { id: string };
  const spent = await w.rpc("voucher_save_draft", { p_voucher: { type: "expense", cash_account_id: w.box, category_account_id: expense.id, amount: 10000 } });
  await w.rpc("voucher_post", { p_voucher_id: spent.id });

  await open(w, page, sale.id);
  await clickHydrated(button(page));
  const dialog = dialogOf(page, sale.number);
  await expect(confirm(dialog)).toBeDisabled();
  await dialog.getByRole("button", { name: "تراجع" }).last().click();
  await expect(dialog).toHaveCount(0);
  await button(page).click();
  await dialog.getByLabel("سبب الإلغاء").fill("سُجّلت مرتين");
  await confirm(dialog).click();
  await expect(negativeCashDialog(page)).toContainText("10,000", { timeout: 20_000 });
  await negativeCashDialog(page).getByRole("button", { name: "ارجع" }).last().click();
  await expect(dialog.getByText("لم تُلغَ الفاتورة: رصيد الخزينة أو البنك لا يكفي لرد المبلغ.")).toBeVisible({ timeout: 20_000 });
  await expect(dialog.getByLabel("سبب الإلغاء"), "his reason stays").toHaveValue("سُجّلت مرتين");
  expect(await statusOf(w, sale.id)).toBe("posted");

  await confirm(dialog).click();
  await recordAnyway(page);
  await expectNotice(page, "success", "أُلغيت الفاتورة.", { timeout: 20_000 });
  const said = page.getByTestId("invoice-cancelled");
  await expect(said).toHaveText("أُلغيت هذه الفاتورة: سُجّلت مرتين", { timeout: 20_000 });
  await expect(page.locator("#main").getByText(/^ألغاها المالك في \d\d\/\d\d\/\d{4} \d\d:\d\d$/)).toBeVisible();
  await expect(button(page)).toHaveCount(0);
  expect([await statusOf(w, sale.id), await inStock(w)]).toEqual(["cancelled", 100]);
  const { rows } = must(await w.db.rpc("report_cash_movement", { p_company_id: w.id, p_filters: {} }), "cash") as { rows: { currency: string; closing: number }[] };
  expect(Number(rows.find((x) => x.currency === "SDG")!.closing)).toBe(-10000);

  await page.getByRole("link", { name: "القيد العكسي" }).click();
  await expect(page).toHaveURL(/\/accounting\/journals\/[0-9a-f-]{36}/, { timeout: 20_000 });
  await page.goto(`/${w.id}/sales/invoices`);
  await expect(page.getByTestId(`invoice-${sale.number}`)).toContainText("ملغاة", { timeout: 20_000 });
});

test("a receipt posted while the dialog is open refuses it there; known from the start it leaves nothing to write; cancelled, the invoice can be too", async ({ page }) => {
  test.setTimeout(180_000);
  const w = await world(page);
  const sale = await sell(w, 2, "credit");
  await open(w, page, sale.id);
  await clickHydrated(button(page));
  const dialog = dialogOf(page, sale.number);
  await dialog.getByLabel("سبب الإلغاء").fill("خطأ في العميل");
  const receipt = await w.rpc("customer_receipt_post", { p_receipt: { request_id: crypto.randomUUID(), customer_id: w.customer, cash_account_id: w.box, amount: 10000, allocations: [{ invoice_id: sale.id, amount: 10000 }] } });
  await confirm(dialog).click();
  const settled = "حُصّل من هذه الفاتورة بعد البيع. ألغِ سند القبض أولاً من «السندات»، ثم ألغِ الفاتورة.";
  await expect(dialog.getByText(settled)).toBeVisible({ timeout: 20_000 });
  await expect(dialog.getByLabel("سبب الإلغاء")).toHaveValue("خطأ في العميل");

  await open(w, page, sale.id);
  await clickHydrated(button(page));
  await expect(dialog.getByTestId("invoice-cancel-block")).toHaveText(settled);
  await expect(dialog.getByRole("textbox")).toHaveCount(0);
  await expect(confirm(dialog)).toBeDisabled();

  await w.rpc("voucher_cancel", { p_voucher_id: receipt.id, p_reason: "خطأ" });
  await open(w, page, sale.id);
  await clickHydrated(button(page));
  await dialog.getByLabel("سبب الإلغاء").fill("خطأ في العميل");
  await confirm(dialog).click();
  await expect(page.getByTestId("invoice-cancelled")).toBeVisible({ timeout: 20_000 });
  expect(await statusOf(w, sale.id)).toBe("cancelled");
});

test("delivered in part: what to do is said; its note reversed, it is cancelled", async ({ page }) => {
  test.setTimeout(180_000);
  const w = await world(page);
  const sale = await sell(w, 5, "credit", { delivery_mode: "later" });
  const line = must(await w.db.from("sales_invoice_lines").select("id").eq("invoice_id", sale.id).single(), "line") as { id: string };
  const note = await w.rpc("delivery_note_post", { p_note: { request_id: crypto.randomUUID(), invoice_id: sale.id, warehouse_id: w.wh.id, lines: [{ invoice_line_id: line.id, qty: 2 }] } });
  await open(w, page, sale.id);
  await clickHydrated(button(page));
  const dialog = dialogOf(page, sale.number);
  await expect(dialog.getByTestId("invoice-cancel-block")).toContainText("إن لم تخرج البضاعة فاعكس أذون التسليم ثم ألغِ الفاتورة.");
  await expect(confirm(dialog)).toBeDisabled();
  await w.rpc("delivery_note_reverse", { p_note_id: note.id, p_reason: "لم تخرج", p_request_id: crypto.randomUUID() });
  await open(w, page, sale.id);
  await clickHydrated(button(page));
  await dialog.getByLabel("سبب الإلغاء").fill("لم يستلم العميل");
  await confirm(dialog).click();
  await expect(page.getByTestId("invoice-cancelled")).toBeVisible({ timeout: 20_000 });
  expect([await statusOf(w, sale.id), await inStock(w)]).toEqual(["cancelled", 100]);
});

test("goods counted after the sale are warned of, with the count's number, and not those sold after the counting; a till's sale has a line in place of the button, and the server refuses it", async ({ page }) => {
  test.setTimeout(180_000);
  const w = await world(page);
  const sale = await sell(w, 2, "cash");
  // the goods never left: 100 are on the shelf
  const count = await w.rpc("stock_count_start", { p_warehouse_id: w.wh.id, p_scope: { item_ids: [w.item], request_id: crypto.randomUUID() } });
  await w.rpc("stock_count_record", { p_count_id: count.id, p_lines: [{ item_id: w.item, counted_qty: 100 }] });
  const later = await sell(w, 1, "cash"); // sold after the counting, before its post: the count did not see these goods
  await w.rpc("stock_count_submit", { p_count_id: count.id });
  await w.rpc("stock_count_post", { p_count_id: count.id });
  expect(await inStock(w)).toBe(99);
  await open(w, page, sale.id);
  await clickHydrated(button(page));
  const dialog = dialogOf(page, sale.number);
  await expect(dialog.getByTestId("invoice-counted-after")).toContainText("اعتُمد جرد لصنف من هذه الفاتورة بعد بيعها.");
  await expect(dialog.getByRole("link", { name: String(count.number) })).toHaveAttribute("href", new RegExp(`/inventory/counts/${count.id}`));
  await dialog.getByLabel("سبب الإلغاء").fill("لم يستلم العميل");
  await confirm(dialog).click();
  await expect(page.getByTestId("invoice-cancelled")).toBeVisible({ timeout: 20_000 });
  await open(w, page, later.id);
  await clickHydrated(button(page));
  await expect(dialogOf(page, later.number).getByLabel("سبب الإلغاء")).toBeVisible();
  await expect(page.getByTestId("invoice-counted-after")).toHaveCount(0);

  const terminal = await w.rpc("terminal_register", { p_branch_id: w.wh.branch_id, p_name: "الكاشير 1", p_fingerprint: `fp-${stamp()}` });
  await w.rpc("terminal_approve", { p_terminal_id: terminal.id });
  const till = must(await w.db.from("pos_terminals").select("code").eq("id", terminal.id).single(), "till") as { code: string };
  const me = must(await w.db.from("company_members").select("id").eq("company_id", w.id).eq("role", "owner").single(), "owner") as { id: string };
  const unit = must(await w.db.from("item_units").select("id").eq("company_id", w.id).eq("item_id", w.item).single(), "unit") as { id: string };
  const shift = crypto.randomUUID(), pos = crypto.randomUUID();
  const synced = await w.rpc("pos_sync", { p_terminal_id: terminal.id, p_batch: { docs: [
    { seq: 1, kind: "shift", payload: { client_uuid: shift, cashier_member_id: me.id, opened_at: new Date(Date.now() - 1000).toISOString(), opening_cash: "0" } },
    { seq: 2, kind: "invoice", payload: { client_uuid: pos, number: `${till.code}-000001`, shift_client_uuid: shift, cashier_member_id: me.id, client_created_at: new Date().toISOString(), customer_id: null, currency: "SDG",
      lines: [{ item_id: w.item, item_unit_id: unit.id, qty: "1", unit_price: "5000", discount: "0", tax_id: null, tax_amount: "0", line_total: "5000", weight_from_barcode: false }],
      discount: "0", totals: { subtotal: "5000", discount_total: "0", tax_total: "0", total: "5000" }, payments: [{ method: "cash", amount: "5000", currency: "SDG" }], change_due: "0", type: "invoice" } }] } });
  expect((synced.results as { status: string }[]).map((r) => r.status)).toEqual(["posted", "posted"]);
  await open(w, page, pos);
  await expect(page.getByTestId("invoice-till")).toHaveText("فاتورة نقطة بيع: لا تُلغى من هنا، سجّل مرتجعاً.", { timeout: 20_000 });
  await expect(button(page)).toHaveCount(0);
  const refused = await w.db.rpc("sales_invoice_cancel", { p_company_id: w.id, p_invoice_id: pos, p_reason: "خطأ" });
  expect([refused.error?.message, JSON.parse(refused.error?.details ?? "{}")]).toEqual(["IN_USE", { reason: "pos_sale" }]);
});
