import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { clickHydrated, hydrated } from "./hydration";
import { expectNotice } from "./notice";
import { openOptions, pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, joinByInvite, probeSupabase } from "./support";

// A purchase into two warehouses (T013) against a real database (CI: local stack; elsewhere it names why it skips): the full form, a numbered paper for each
// warehouse, the storekeeper who reads and sees no price, a return from the second warehouse, and a cancelled purchase whose papers are cancelled with it.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const [LOCAL, DOMAIN] = (process.env.E2E_EMAIL ?? "e2e@mizan.test").split("@");
const testEmail = (tag: string) => `${LOCAL}+e2e-${tag}${stamp()}@${DOMAIN}`;
let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });
const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => { if (r.error) throw new Error(`${what}: ${r.error.message}`); return r.data; };

type World = { email: string; id: string; db: SupabaseClient; code: string; item: string; unit: string; main: string; back: string; supplier: { id: string; code: string; name: string } };
/** An owner, one branch with two warehouses, an item without stock, a supplier in pounds. */
async function world(page: Page): Promise<World> {
  const email = testEmail("receipt-owner");
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("مخازن النيل");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const id = page.url().split("/").pop()!;
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  const wh = must(await db.from("warehouses").select("id,branch_id").eq("company_id", id).eq("kind", "normal").single(), "warehouse") as { id: string; branch_id: string };
  must(await db.rpc("warehouse_upsert", { p_company_id: id, p_warehouse: { code: "BACK", name_ar: "مخزن الخلف", branch_id: wh.branch_id } }), "warehouse_upsert");
  const back = must(await db.from("warehouses").select("id").eq("company_id", id).eq("code", "BACK").single(), "back") as { id: string };
  const unit = must(await db.from("units").select("id").eq("company_id", id).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await db.from("price_lists").select("id").eq("company_id", id).eq("is_default", true).single(), "price list") as { id: string };
  const code = `GRN${stamp().slice(-6)}`;
  const item = must(await db.rpc("item_upsert", { p_company_id: id, p_item: { code, name_ar: "أرز النيل", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }] } }), "item_upsert") as { id: string };
  const s = must(await db.rpc("supplier_upsert", { p_company_id: id, p_supplier: { name: "شركة الحبوب", currency: "SDG", phone: "0912345678" } }), "supplier_upsert") as { id: string };
  const supplier = must(await db.from("suppliers").select("id,code,name").eq("id", s.id).single(), "supplier") as World["supplier"];
  return { email, id, db, code, item: item.id, unit: unit.id, main: wh.id, back: back.id, supplier };
}
const stock = async (w: World) => {
  const rows = must(await w.db.from("stock_balances").select("warehouse_id,qty").eq("company_id", w.id), "balances") as { warehouse_id: string; qty: number }[];
  const of = (id: string) => rows.filter((r) => r.warehouse_id === id).reduce((n, r) => n + Number(r.qty), 0);
  return [of(w.main), of(w.back)];
};

test("bought 20 into two warehouses: a paper for each, the storekeeper sees no price, 3 go back from the second", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await world(page);

  // the full form: 8 into the second warehouse, then the same item again for the invoice's own: 12
  await page.goto(`/${w.id}/purchases/invoices/new`);
  await pickOption(selectField(page, "المورد"), w.supplier.code, w.supplier.name);
  const picker = page.getByRole("combobox", { name: "ابحث عن صنف أو امسح الباركود" });
  const qty = page.getByLabel("كمية أرز النيل", { exact: true }), cost = page.getByLabel("سعر شراء أرز النيل", { exact: true }), store = page.getByLabel("مخزن أرز النيل", { exact: true });
  await picker.fill(w.code);
  await picker.press("Enter");
  await expect(qty).toHaveCount(1, { timeout: 20_000 });
  await qty.fill("8");
  await cost.fill("3000");
  await store.selectOption(w.back);
  await picker.fill(w.code);
  await picker.press("Enter");
  await expect(qty).toHaveCount(2, { timeout: 20_000 });
  await qty.last().fill("12");
  await cost.last().fill("3000");
  await expect(store.last()).toHaveValue(w.main);
  await page.getByRole("radio", { name: "آجل (على حساب المورد)" }).check();
  await expect(page.getByTestId("purchase-total")).toContainText("60,000");
  await clickHydrated(page.getByRole("button", { name: "رحّل الفاتورة" }));
  await expect(page.getByTestId("purchase-posted")).toBeVisible({ timeout: 20_000 });
  expect(await stock(w)).toEqual([12, 8]);
  await page.getByRole("link", { name: "افتح الفاتورة" }).click();
  await expect(page).toHaveURL(/\/purchases\/invoices\/[0-9a-f-]{36}/, { timeout: 20_000 });
  const invoice = /invoices\/([0-9a-f-]{36})/.exec(page.url())![1];
  await expect(page.getByRole("link", { name: /^GRN-/ })).toHaveCount(2, { timeout: 20_000 });

  // printed together, a sheet each
  await page.goto(`/${w.id}/inventory/receipts/print?invoice=${invoice}`);
  await expect(page.getByTestId("slip-paper")).toHaveCount(2, { timeout: 20_000 });

  // the storekeeper opens the second warehouse's paper: the goods, no price, no link to the purchase
  const papers = must(await w.db.from("receipt_notes").select("id,number,warehouse_id,status").eq("company_id", w.id), "papers") as { id: string; number: string; warehouse_id: string; status: string }[];
  expect(papers.map((p) => p.status)).toEqual(["posted", "posted"]);
  const paper = papers.find((p) => p.warehouse_id === w.back)!;
  const email = testEmail("receipt-store");
  await page.goto(`/${w.id}/settings/members`);
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("الدور").selectOption("storekeeper");
  await page.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await page.getByRole("button", { name: "أرسل الدعوة" }).click();
  const keeper = await (await browser.newContext()).newPage();
  await joinByInvite(keeper, await page.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue(), PASSWORD);
  await expect(keeper.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  await keeper.goto(`/${w.id}/inventory/receipts/${paper.id}`);
  await expect(keeper.getByRole("heading", { level: 1 })).toContainText(paper.number, { timeout: 20_000 });
  await expect(keeper.getByTestId(`line-${w.code}`)).toContainText("8");
  expect(await keeper.locator("#main").innerText()).not.toMatch(/3,?000|24,?000|60,?000/);
  await expect(keeper.getByRole("link", { name: /PUR-/ })).toHaveCount(0);

  // 3 of the second warehouse's go back, from there
  await page.goto(`/${w.id}/purchases/invoices/${invoice}`);
  await page.getByRole("link", { name: "أرجع بضاعة" }).click();
  const from = page.getByRole("group", { name: "من أي مخزن ترجع؟" });
  await expect(from).toBeVisible({ timeout: 20_000 });
  await clickHydrated(from.getByRole("radio", { name: "مخزن الخلف" }));
  const back = page.getByLabel("كمية أرز النيل المرتجعة");
  await expect(back).toHaveCount(1);
  await back.fill("3");
  await page.getByRole("button", { name: "سجّل المرتجع" }).click();
  const confirm = page.getByRole("dialog", { name: "تسجيل مرتجع البضاعة" });
  await expect(confirm).toContainText("من «مخزن الخلف»");
  await confirm.getByRole("button", { name: "نعم، سجّل" }).click();
  await expect(page.getByTestId("return-saved")).toBeVisible({ timeout: 20_000 });
  expect(await stock(w)).toEqual([12, 5]);
});

test("a purchase into two warehouses is cancelled: the goods leave both and its papers are cancelled with it", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const line = (qty: number, warehouse_id: string | null) => ({ item_id: w.item, unit_id: w.unit, qty, unit_cost: 3000, warehouse_id });
  const draft = must(await w.db.rpc("purchase_invoice_save_draft", { p_company_id: w.id, p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.main, supplier_id: w.supplier.id, lines: [line(4, null), line(6, w.back)] } }), "draft") as { id: string };
  must(await w.db.rpc("purchase_invoice_post", { p_company_id: w.id, p_invoice_id: draft.id, p_request_id: crypto.randomUUID() }), "post");
  expect(await stock(w)).toEqual([4, 6]);
  await page.goto(`/${w.id}/purchases/invoices/${draft.id}`);
  await clickHydrated(page.getByRole("button", { name: "ألغِ الفاتورة" }));
  const dialog = page.getByRole("dialog", { name: "إلغاء فاتورة المشتريات" });
  await dialog.getByLabel("سبب الإلغاء").fill("سُجّلت مرتين");
  await dialog.getByRole("button", { name: "نعم، ألغِ" }).click();
  await expectNotice(page, "success", "أُلغيت فاتورة المشتريات", { timeout: 20_000 });
  expect(await stock(w)).toEqual([0, 0]);
  const papers = must(await w.db.from("receipt_notes").select("id,status").eq("company_id", w.id), "papers") as { id: string; status: string }[];
  expect(papers.map((p) => p.status)).toEqual(["reversed", "reversed"]);
  await page.goto(`/${w.id}/inventory/receipts/${papers[0].id}`);
  await expect(page.getByText("أُلغي هذا الإذن مع فاتورته", { exact: false })).toContainText("سُجّلت مرتين", { timeout: 20_000 });
});

test("a page older than the system cannot put a draft of two warehouses into one: its body is refused, it is told to refresh, and nothing is posted (ref 44)", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const line = (qty: number, warehouse_id: string | null) => ({ item_id: w.item, unit_id: w.unit, qty, unit_cost: 3000, warehouse_id });
  const draft = must(await w.db.rpc("purchase_invoice_save_draft", { p_company_id: w.id, p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.main, supplier_id: w.supplier.id, lines: [line(4, null), line(6, w.back)] } }), "draft") as { id: string };
  const rows = async () => {
    const count = async (table: string) => { const r = await w.db.from(table).select("*", { count: "exact", head: true }).eq("company_id", w.id); if (r.error) throw new Error(`${table}: ${r.error.message}`); return r.count; };
    const lines = must(await w.db.from("purchase_invoice_lines").select("line_no,qty,warehouse_id").eq("invoice_id", draft.id).order("line_no"), "lines");
    const invoice = must(await w.db.from("purchase_invoices").select("status,number,updated_at").eq("id", draft.id).single(), "invoice");
    return { invoice, lines, moves: await count("stock_moves"), entries: await count("journal_entries"), papers: await count("receipt_notes") };
  };
  const before = await rows();
  expect(before).toMatchObject({ invoice: { status: "draft", number: null }, moves: 0, papers: 0 });

  // the press of such a page: the same action, and no word of a line's warehouse in its body
  let stripped = 0;
  await page.route(`**/${w.id}/purchases/invoices/new**`, async (route) => {
    const r = route.request(), body = r.method() === "POST" ? r.postData() : null;
    if (!body?.includes('"warehouseId"') || !body.includes('"lines"')) return route.continue();
    const args = JSON.parse(body) as { invoice: { lines: { warehouseId?: unknown }[] } }[];
    for (const l of args[0].invoice.lines) { delete l.warehouseId; stripped += 1; }
    return route.continue({ postData: JSON.stringify(args) });
  });
  await page.goto(`/${w.id}/purchases/invoices/new?draft=${draft.id}`);
  await expect(page.getByLabel("كمية أرز النيل", { exact: true })).toHaveCount(2, { timeout: 20_000 });
  await clickHydrated(page.getByRole("button", { name: "رحّل الفاتورة" }));
  await expect(page.getByTestId("purchase-error")).toContainText("حدّث الصفحة", { timeout: 20_000 });
  expect(stripped).toBe(2);
  await expect(page.getByTestId("purchase-posted")).toHaveCount(0);
  expect(await rows()).toEqual(before);
});

/** A posted purchase of 10 into the main warehouse (and `more`, on lines of their own) and 6 into the second, received later. */
async function boughtLater(w: World, more: number[] = []): Promise<string> {
  const line = (qty: number, warehouse_id: string | null) => ({ item_id: w.item, unit_id: w.unit, qty, unit_cost: 3000, warehouse_id });
  const draft = must(await w.db.rpc("purchase_invoice_save_draft", { p_company_id: w.id, p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.main, supplier_id: w.supplier.id, receipt_mode: "later", lines: [line(10, null), ...more.map((q) => line(q, null)), line(6, w.back)] } }), "later draft") as { id: string };
  must(await w.db.rpc("purchase_invoice_post", { p_company_id: w.id, p_invoice_id: draft.id, p_request_id: crypto.randomUUID() }), "later post");
  return draft.id;
}

test("bought now, received later: the storekeeper receives on a phone, an answer lost on the way is one note, and a note is cancelled", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await world(page);

  // the full form, received later: the supplier is owed, the warehouse is empty
  await page.goto(`/${w.id}/purchases/invoices/new`);
  await pickOption(selectField(page, "المورد"), w.supplier.code, w.supplier.name);
  const picker = page.getByRole("combobox", { name: "ابحث عن صنف أو امسح الباركود" });
  await picker.fill(w.code);
  await picker.press("Enter");
  const qty = page.getByLabel("كمية أرز النيل", { exact: true });
  await expect(qty).toHaveCount(1, { timeout: 20_000 });
  await qty.fill("10");
  await page.getByLabel("سعر شراء أرز النيل", { exact: true }).fill("3000");
  await page.getByRole("radio", { name: "استلام لاحق" }).check();
  await page.getByRole("radio", { name: "آجل (على حساب المورد)" }).check();
  await clickHydrated(page.getByRole("button", { name: "رحّل الفاتورة" }));
  await expect(page.getByTestId("purchase-posted")).toContainText("البضاعة لم تدخل المخزن بعد", { timeout: 20_000 });
  expect(await stock(w)).toEqual([0, 0]);
  await page.getByRole("link", { name: "افتح الفاتورة" }).click();
  await expect(page).toHaveURL(/\/purchases\/invoices\/[0-9a-f-]{36}/, { timeout: 20_000 });
  const invoice = /invoices\/([0-9a-f-]{36})/.exec(page.url())![1];
  await expect(page.getByText("لم تُستلم", { exact: true })).toBeVisible({ timeout: 20_000 });

  // the storekeeper, on a phone: from the list to the form; no price, no link to the purchase
  const email = testEmail("later-store");
  await page.goto(`/${w.id}/settings/members`);
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("الدور").selectOption("storekeeper");
  await page.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await page.getByRole("button", { name: "أرسل الدعوة" }).click();
  const keeper = await (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage();
  await joinByInvite(keeper, await page.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue(), PASSWORD);
  await expect(keeper.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  await keeper.goto(`/${w.id}/inventory/receipts`);
  await expect(keeper.getByTestId(/^unreceived-PUR/)).toHaveCount(1, { timeout: 20_000 });
  expect(await keeper.locator("#main").innerText()).not.toMatch(/3,?000|30,?000|القيمة/);
  await expect(keeper.getByRole("link", { name: /PUR-/ })).toHaveCount(0);
  await keeper.getByRole("link", { name: "استلم", exact: true }).click();
  const now = keeper.getByLabel(/^الكمية المستلمة أرز النيل/), send = keeper.getByRole("button", { name: "استلم وأصدر الإذن" });
  await expect(now).toHaveValue("10", { timeout: 20_000 });
  await now.fill("4");
  await keeper.getByLabel("اسم المسلِّم (اختياري)").fill("السائق");

  // the first press arrives and its answer is lost; the second one finds the same note
  let presses = 0;
  await keeper.route(`**/${w.id}/inventory/receipts/new**`, async (route) => {
    if (route.request().method() !== "POST") return route.continue();
    presses += 1;
    if (presses > 1) return route.continue();
    await route.fetch();
    return route.abort();
  });
  await clickHydrated(send);
  await expect.poll(() => stock(w), { timeout: 20_000 }).toEqual([4, 0]);
  await expect(send).toBeEnabled({ timeout: 20_000 });
  await expect(now).toHaveValue("4");
  await send.click();
  await expect(keeper).toHaveURL(/\/inventory\/receipts\/[0-9a-f-]{36}/, { timeout: 20_000 });
  await expect(keeper.getByRole("heading", { level: 1 })).toContainText(/GRN-/);
  await expect(keeper.getByTestId(`line-${w.code}`)).toContainText("6"); // what is left
  expect(presses).toBe(2);
  expect(await stock(w)).toEqual([4, 0]);
  const notes = must(await w.db.from("receipt_notes").select("id,status").eq("company_id", w.id), "notes") as { id: string }[];
  expect(notes).toHaveLength(1);

  // the owner: how much arrived; what arrived can go back (T013 PR 3); the Excel file; then the note is cancelled and its goods are awaited again
  await page.goto(`/${w.id}/purchases/invoices/${invoice}`);
  await expect(page.getByText("استُلمت جزئيًا (4 من 10)")).toBeVisible({ timeout: 20_000 });
  await expect(page.getByRole("link", { name: "أرجع بضاعة" })).toHaveCount(1);
  const csv = await (await page.request.get(`/api/inventory/receipts/export?company=${w.id}`)).text();
  expect(csv.trim().split("\r\n")).toHaveLength(2);
  expect(csv).not.toContain("18000");
  await page.goto(`/${w.id}/inventory/receipts/${notes[0].id}`);
  await clickHydrated(page.getByRole("button", { name: "ألغِ الإذن" }));
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("سبب الإلغاء").fill("كُتبت الكمية خطأ");
  await dialog.getByRole("button", { name: "ألغِ الإذن" }).click();
  await expectNotice(page, "success", "أُلغي الإذن", { timeout: 20_000 });
  await expect(page.getByText(/كُتبت الكمية خطأ/)).toBeVisible({ timeout: 20_000 });
  expect(await stock(w)).toEqual([0, 0]);
});

test("a purchase received later cannot be cancelled while a note of it stands: the refusal names the note; and the list keeps the other warehouse's goods", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const id = await boughtLater(w);
  const lines = must(await w.db.from("purchase_invoice_lines").select("id,warehouse_id").eq("invoice_id", id).order("line_no"), "lines") as { id: string }[];
  const note = must(await w.db.rpc("receipt_note_post", { p_company_id: w.id, p_note: { request_id: crypto.randomUUID(), invoice_id: id, warehouse_id: w.main, lines: [{ invoice_line_id: lines[0].id, qty: 10 }] } }), "note") as { number: string };
  await page.goto(`/${w.id}/inventory/receipts`);
  await expect(page.getByTestId(/^unreceived-PUR/)).toHaveCount(1, { timeout: 20_000 });
  await expect(page.getByTestId("unreceived-total")).toContainText("18,000");
  await page.goto(`/${w.id}/purchases/invoices/${id}`);
  await clickHydrated(page.getByRole("button", { name: "ألغِ الفاتورة" }));
  const dialog = page.getByRole("dialog", { name: "إلغاء فاتورة المشتريات" });
  await dialog.getByLabel("سبب الإلغاء").fill("سُجّلت مرتين");
  await dialog.getByRole("button", { name: "نعم، ألغِ" }).click();
  await expect(page.getByTestId("purchase-error")).toContainText(note.number, { timeout: 20_000 });
  expect(await stock(w)).toEqual([10, 0]);
});

test("a page older than the system cannot put a saved purchase that is received later into the warehouse: its body is refused and it is told to refresh", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const draft = must(await w.db.rpc("purchase_invoice_save_draft", { p_company_id: w.id, p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.main, supplier_id: w.supplier.id, receipt_mode: "later", lines: [{ item_id: w.item, unit_id: w.unit, qty: 4, unit_cost: 3000, warehouse_id: null }] } }), "draft") as { id: string };
  // the press of main's page before this feature: the same action, and no word of how the goods are received
  let stripped = 0;
  await page.route(`**/${w.id}/purchases/invoices/new**`, async (route) => {
    const r = route.request(), body = r.method() === "POST" ? r.postData() : null;
    if (!body?.includes('"receiptMode"')) return route.continue();
    const args = JSON.parse(body) as { invoice: { receiptMode?: unknown; expectedArrivalDate?: unknown } }[];
    delete args[0].invoice.receiptMode; delete args[0].invoice.expectedArrivalDate; stripped += 1;
    return route.continue({ postData: JSON.stringify(args) });
  });
  await page.goto(`/${w.id}/purchases/invoices/new?draft=${draft.id}`);
  await expect(page.getByRole("radio", { name: "استلام لاحق" })).toBeChecked({ timeout: 20_000 });
  await clickHydrated(page.getByRole("button", { name: "رحّل الفاتورة" }));
  await expect(page.getByTestId("purchase-error")).toContainText("حدّث الصفحة", { timeout: 20_000 });
  expect(stripped).toBe(1);
  const now = must(await w.db.from("purchase_invoices").select("status,number,receipt_mode").eq("id", draft.id).single(), "invoice");
  expect(now).toEqual({ status: "draft", number: null, receipt_mode: "later" });
  expect(await stock(w)).toEqual([0, 0]);
});

type SentNote = { requestId: string; warehouseId: string; lines: { qty: string }[] };
/** The bodies the receiving form sends. `lose`: the first one reaches the server and its answer does not come back. */
async function sentNotes(page: Page, w: World, lose = false): Promise<SentNote[]> {
  const sent: SentNote[] = [];
  await page.route(`**/${w.id}/inventory/receipts/new**`, async (route) => {
    const r = route.request(), body = r.method() === "POST" ? r.postData() : null;
    if (!body?.includes('"requestId"')) return route.continue();
    sent.push((JSON.parse(body) as SentNote[])[0]);
    if (!lose || sent.length > 1) return route.continue();
    await route.fetch();
    return route.abort();
  });
  return sent;
}
/** A colleague receives all of the first warehouse's goods, from another device. */
async function colleague(w: World, invoice: string, qty = 10) {
  const line = must(await w.db.from("purchase_invoice_lines").select("id").eq("invoice_id", invoice).eq("warehouse_id", w.main).single(), "line") as { id: string };
  must(await w.db.rpc("receipt_note_post", { p_company_id: w.id, p_note: { request_id: crypto.randomUUID(), invoice_id: invoice, warehouse_id: w.main, lines: [{ invoice_line_id: line.id, qty }] } }), "colleague");
}
const receiving = (page: Page) => ({ qty: page.getByLabel(/^الكمية المستلمة أرز النيل/), send: page.getByRole("button", { name: "استلم وأصدر الإذن" }), nothing: page.getByTestId("receive-nothing") });
/** The page gets the focus back, and has read what is left again. */
async function backToThePage(page: Page) {
  const read = page.waitForResponse((r) => r.request().method() === "GET" && r.url().includes("/inventory/receipts/new") && r.url().includes("_rsc"), { timeout: 20_000 });
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await (await read).finished();
}
const noteCount = async (w: World) => (must(await w.db.from("receipt_notes").select("id").eq("company_id", w.id), "notes") as unknown[]).length;

test("a colleague receives the warehouse's goods while the form is open: it stays on that warehouse, says so, and moves to the other one only when the person chooses it", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const sent = await sentNotes(page, w);
  const { qty, send, nothing } = receiving(page);
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await colleague(w, invoice, 4);
  await backToThePage(page);
  await expect(page.getByText("أكثر من الباقي (6", { exact: false }).first()).toBeVisible({ timeout: 20_000 });
  await expect(qty).toHaveValue("10"); // marked, not changed
  await colleague(w, invoice, 6);
  await backToThePage(page);
  await expect(nothing).toContainText("استُلم كل ما في «", { timeout: 20_000 });
  await expect(qty).toHaveCount(0);
  await expect(send).toHaveCount(0);
  expect(sent).toHaveLength(0);
  // the other warehouse, by the person's own choice
  await (await openOptions(selectField(page, "استلم في مخزن آخر"))).getByRole("option", { name: "مخزن الخلف" }).click(); // the field leaves with the choice
  await expect(qty).toHaveValue("6");
  await clickHydrated(send);
  await expect.poll(() => stock(w), { timeout: 20_000 }).toEqual([10, 6]);
  expect(sent.map((s) => [s.warehouseId, s.lines.map((l) => l.qty)])).toEqual([[w.back, ["6"]]]);
});

test("the person's own press is refused because a colleague received it all: the refusal stays, and nothing is ever sent for the other warehouse", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const sent = await sentNotes(page, w);
  const { qty, send, nothing } = receiving(page);
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await colleague(w, invoice);
  await clickHydrated(send);
  await expect(nothing).toContainText("استُلم كل ما في «", { timeout: 20_000 });
  await expect(page.getByTestId("receipt-refusal")).toContainText("أرز النيل");
  await backToThePage(page);
  await expect(page.getByTestId("receipt-refusal")).toContainText("أرز النيل");
  await expect(qty).toHaveCount(0);
  await expect(send).toHaveCount(0);
  expect(sent.map((s) => s.warehouseId)).toEqual([w.main]);
  expect(await stock(w)).toEqual([10, 0]);
});

/** What one person meets on a bad line: the note is made, its answer is lost, the phone is locked and opened (the page gets the focus back). */
async function lostAndBack(page: Page, w: World, invoice: string, first: string, kept: string[], stored: number[]) {
  const sent = await sentNotes(page, w, true);
  const { qty, send } = receiving(page);
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(qty.first()).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.first().fill(first);
  await send.click();
  await expect.poll(() => stock(w), { timeout: 20_000 }).toEqual(stored);
  await expect(send).toBeEnabled({ timeout: 20_000 });
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.waitForTimeout(3000); // a read of the page would have changed the form by now
  await send.click();
  await expect.poll(() => sent.length, { timeout: 20_000 }).toBe(2);
  expect(sent[1]).toEqual(sent[0]); // the same request, whole
  expect(sent[0].lines.map((l) => l.qty)).toEqual(kept);
  await expect(page).toHaveURL(/\/inventory\/receipts\/[0-9a-f-]{36}/, { timeout: 20_000 });
  expect(await stock(w)).toEqual(stored);
  expect(await noteCount(w)).toBe(1);
  return sent;
}

test("one person, part of the goods, the answer lost, the phone locked and opened, pressed again: one note; the rest is a second note under a request of its own", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w, [8]);
  const sent = await lostAndBack(page, w, invoice, "4", ["4", "8"], [12, 0]);
  const { qty, send, nothing } = receiving(page);
  await page.getByRole("link", { name: "استلم الباقي" }).click();
  // two warehouses still wait: the person says which
  await expect(nothing).toBeVisible({ timeout: 20_000 });
  await pickOption(selectField(page.locator("#main"), "المخزن الذي يُستلم فيه"), "الرئيسي");
  await expect(qty).toHaveCount(1);
  await expect(qty).toHaveValue("6");
  await expect(qty).toBeEnabled();
  await clickHydrated(send);
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(2);
  expect(await stock(w)).toEqual([18, 0]);
  expect(sent).toHaveLength(3);
  expect(sent[2].requestId).not.toBe(sent[0].requestId);
});

test("one person, all of the warehouse's goods, the answer lost, the phone locked and opened, pressed again: one note, and nothing for the other warehouse", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const sent = await lostAndBack(page, w, await boughtLater(w), "10", ["10"], [10, 0]);
  expect(sent.map((s) => s.warehouseId)).toEqual([w.main, w.main]);
});

/** The session ends on this device while the form is open; the page stays, and the person signs in again in another tab, as the dialog says. */
const sessionOver = (page: Page) => page.context().clearCookies();
async function signInAgain(page: Page, w: World) {
  const tab = await page.context().newPage();
  await tab.goto("/login");
  await tab.getByLabel("البريد الإلكتروني").fill(w.email);
  await tab.getByLabel("كلمة المرور").fill(PASSWORD);
  await tab.getByRole("button", { name: "ادخل", exact: true }).click();
  await tab.waitForURL((u) => u.pathname !== "/login", { timeout: 20_000 });
  await tab.close();
}
const closedDialog = (page: Page) => page.getByRole("dialog", { name: "أُغلقت جلستك على هذا الجهاز" });
const focusAgain = async (page: Page) => { await page.evaluate(() => window.dispatchEvent(new Event("focus"))); await page.waitForTimeout(3000); };

test("the session is over when the person presses: the form stays with what is typed, and after the sign-in the same request makes one note", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const sent = await sentNotes(page, w);
  const { qty, send } = receiving(page);
  const here = `/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`;
  await page.goto(here);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("4");
  await page.getByLabel("اسم المسلِّم (اختياري)").fill("السائق");
  await sessionOver(page);
  await send.click();
  await expect(closedDialog(page)).toContainText("ولن يُقبل شيء من هذه الصفحة حتى تدخل من جديد", { timeout: 20_000 });
  await expect(closedDialog(page)).not.toContainText("ربما سُجّلت");
  await closedDialog(page).getByRole("button", { name: "ابقَ في الصفحة" }).click();
  await focusAgain(page); // still signed out: reading the page again would leave it for the sign-in
  expect(page.url()).toContain(here);
  await expect(qty).toHaveValue("4");
  await expect(qty).toBeEnabled();
  await expect(page.getByLabel("اسم المسلِّم (اختياري)")).toHaveValue("السائق");
  expect(await noteCount(w)).toBe(0);
  await signInAgain(page, w);
  await send.click();
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(1);
  expect(sent).toHaveLength(2);
  expect(sent[1]).toEqual(sent[0]);
  expect([await noteCount(w), await stock(w)]).toEqual([1, [4, 0]]);
});

test("the answer is lost, then the session is over: after the sign-in the press sends the same request, and there is one note", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const sent = await sentNotes(page, w, true);
  const { qty, send } = receiving(page);
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("4");
  await send.click();
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(1);
  await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible({ timeout: 20_000 });
  await expect(send).toBeEnabled();
  await sessionOver(page);
  await send.click();
  await expect(closedDialog(page)).toContainText("ربما سُجّلت", { timeout: 20_000 });
  await expect(closedDialog(page)).not.toContainText("لم يُحفظ شيء");
  await closedDialog(page).getByRole("button", { name: "ابقَ في الصفحة" }).click();
  await focusAgain(page);
  await expect(qty).toHaveValue("4");
  await expect(qty).toBeDisabled();
  await signInAgain(page, w);
  await send.click();
  await expect(page).toHaveURL(/\/inventory\/receipts\/[0-9a-f-]{36}/, { timeout: 20_000 });
  expect(sent).toHaveLength(3);
  expect([sent[1], sent[2]]).toEqual([sent[0], sent[0]]);
  expect([await noteCount(w), await stock(w)]).toEqual([1, [4, 0]]);
});

test("the app had no answer from the database, though the note was made: the form stands, the same request goes again, one note; then the form shows what is truly left", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const { qty, send } = receiving(page);
  const sent: SentNote[] = [];
  await page.route(`**/${w.id}/inventory/receipts/new**`, async (route) => {
    const r = route.request(), body = r.method() === "POST" ? r.postData() : null;
    if (!body?.includes('"requestId"')) return route.continue();
    sent.push((JSON.parse(body) as SentNote[])[0]);
    if (sent.length > 1) return route.continue();
    // recorded; the action answers what it answers for a gateway's 504 (repository.test.ts)
    const answer = await route.fetch();
    const text = (await answer.text()).replace(/\{"ok":true,"data":\{.*\}/, '{"ok":false,"code":"UNKNOWN","detail":{"reason":"network"}}');
    expect(text).toContain('"reason":"network"');
    return route.fulfill({ response: answer, body: text });
  });
  const here = `/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`;
  await page.goto(here);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("8");
  await send.click();
  await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible({ timeout: 20_000 });
  expect(await noteCount(w)).toBe(1);
  await focusAgain(page);
  await expect(qty).toHaveValue("8");
  await expect(qty).toBeDisabled();
  await expect(page.getByText("أكثر من الباقي", { exact: false })).toHaveCount(0);
  await send.click();
  await expect(page).toHaveURL(/\/inventory\/receipts\/[0-9a-f-]{36}/, { timeout: 20_000 });
  expect(sent).toHaveLength(2);
  expect(sent[1]).toEqual(sent[0]);
  expect([await noteCount(w), await stock(w)]).toEqual([1, [8, 0]]);
  await page.goto(here);
  await expect(qty).toHaveValue("2", { timeout: 20_000 });
});

test("a colleague cancels a note while the form is open: what is left rises and no quantity changes; opened again from the list, it receives", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const sent = await sentNotes(page, w);
  const { qty, send, nothing } = receiving(page);
  const over = page.locator("#main").getByText("أكثر من الباقي", { exact: false }).filter({ visible: true }).first();
  const cancelled = async () => {
    const note = must(await w.db.from("receipt_notes").select("id").eq("company_id", w.id).eq("status", "posted").single(), "note") as { id: string };
    must(await w.db.rpc("receipt_note_reverse", { p_company_id: w.id, p_note_id: note.id, p_reason: "سُجّل خطأً", p_request_id: crypto.randomUUID() }), "reverse");
  };
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("5");
  await colleague(w, invoice, 7);
  await backToThePage(page);
  await expect(over).toContainText("(3", { timeout: 20_000 });
  await cancelled();
  await backToThePage(page);
  await expect(over).toHaveCount(0, { timeout: 20_000 });
  await expect(qty).toHaveValue("5");
  // all of it taken, the form left for the list, the note cancelled, and «استلم» pressed there: no reload of the browser in between
  await colleague(w, invoice, 10);
  await backToThePage(page);
  await expect(nothing).toBeVisible({ timeout: 20_000 });
  await cancelled();
  await page.getByRole("navigation").getByRole("link", { name: "المشتريات المنتظرة" }).first().click();
  await page.getByRole("dialog", { name: "هل تغادر دون حفظ؟" }).getByRole("button", { name: "غادر دون حفظ" }).click();
  await page.locator(`a[href*="invoice=${invoice}"][href*="${w.main}"]`).first().click();
  await expect(qty).toBeVisible({ timeout: 20_000 });
  await expect(qty).toHaveValue("5");
  await expect(over).toHaveCount(0);
  expect(sent).toHaveLength(0);
  await clickHydrated(send);
  await expect.poll(() => stock(w), { timeout: 20_000 }).toEqual([5, 0]);
  expect(sent.map((s) => [s.warehouseId, s.lines.map((l) => l.qty)])).toEqual([[w.main, ["5"]]]);
});

/** The session's token has run out and Supabase Auth refuses to renew it (its refresh token is unknown there): what a session closed elsewhere comes to. The cookies stay until the app finds out. */
async function renewalRefused(page: Page) {
  const mine = (await page.context().cookies()).filter((c) => /^sb-.+-auth-token(\.\d+)?$/.test(c.name)).sort((a, b) => a.name.localeCompare(b.name, "en", { numeric: true }));
  const session = JSON.parse(Buffer.from(mine.map((c) => c.value).join("").slice("base64-".length), "base64url").toString()) as object;
  const value = "base64-" + Buffer.from(JSON.stringify({ ...session, refresh_token: "goneGoneGone", expires_in: 0, expires_at: Math.floor(Date.now() / 1000) - 60 })).toString("base64url");
  const { name, expires, httpOnly, sameSite, secure, domain, path } = mine[0], base = name.replace(/\.\d+$/, "");
  await page.context().clearCookies({ name: /^sb-/ });
  await page.context().addCookies((value.match(/.{1,3000}/g) ?? []).map((v, i, all) => ({ name: all.length > 1 ? `${base}.${i}` : base, value: v, expires, httpOnly, sameSite, secure, domain, path })));
}
/** The cookies of a storekeeper of the company, signed in on a device of their own. */
async function storekeeper(page: Page, browser: Browser, w: World) {
  await page.goto(`/${w.id}/settings/members`);
  await page.getByLabel("البريد الإلكتروني").fill(testEmail("keeper"));
  await page.getByLabel("الدور").selectOption("storekeeper");
  await page.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await page.getByRole("button", { name: "أرسل الدعوة" }).click();
  const keeper = await (await browser.newContext()).newPage();
  await joinByInvite(keeper, await page.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue(), PASSWORD);
  await expect(keeper.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return keeper.context().cookies();
}
/** 10 wait in the first warehouse; `typed` of them are sent, recorded, and the answer is lost. */
async function sentAndLost(page: Page, w: World, invoice: string, typed: string) {
  page.on("dialog", (d) => void d.accept()); // the browser asks before a page with something typed is reloaded
  const sent = await sentNotes(page, w, true);
  const { qty, send } = receiving(page);
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill(typed);
  await page.getByLabel("اسم المسلِّم (اختياري)").fill("السائق");
  await send.click();
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(1);
  await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible({ timeout: 20_000 });
  return sent;
}
/** The form came back as it was sent, and only the same request can go. */
async function comesBackLocked(page: Page, qty: string) {
  await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible({ timeout: 20_000 });
  const field = page.getByLabel(/^الكمية المستلمة/);
  await expect(field).toHaveCount(1);
  await expect(field).toHaveValue(qty);
  await expect(field).toBeDisabled();
  await expect(page.getByLabel("اسم المسلِّم (اختياري)")).toHaveValue("السائق");
  await expect(page.getByText("أكثر من الباقي", { exact: false })).toHaveCount(0);
}
const noteOpened = (page: Page) => expect(page).toHaveURL(/\/inventory\/receipts\/[0-9a-f-]{36}/, { timeout: 20_000 });

test("the answer is lost, then the renewal of the session is refused: after the sign-in and a reload the form comes back as it was sent, and there is one note", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const sent = await sentAndLost(page, w, invoice, "4");
  await renewalRefused(page);
  await receiving(page).send.click();
  await expect(closedDialog(page)).toContainText("ربما سُجّلت", { timeout: 20_000 });
  await signInAgain(page, w);
  await page.reload(); // whether the refused press left the form on the page or not
  await comesBackLocked(page, "4");
  // from the other warehouse's form, once this one is chosen, nothing but the kept request
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.back}`);
  await expect(receiving(page).qty).toHaveValue("6", { timeout: 20_000 });
  await hydrated(receiving(page).send);
  await (await openOptions(selectField(page.locator("#main"), "المخزن الذي يُستلم فيه"))).getByRole("option", { name: "الرئيسي" }).click(); // the field leaves with the choice
  await comesBackLocked(page, "4");
  await clickHydrated(receiving(page).send);
  await noteOpened(page);
  expect(sent).toHaveLength(3);
  expect([sent[1], sent[2]]).toEqual([sent[0], sent[0]]);
  expect([await noteCount(w), await stock(w)]).toEqual([1, [4, 0]]);
  // judged: nothing is kept any more, the next receipt is a new one
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(receiving(page).qty).toHaveValue("6", { timeout: 20_000 });
  await clickHydrated(receiving(page).send);
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(2);
  expect(sent[3].requestId).not.toBe(sent[0].requestId);
});

test("the first press meets a refused renewal: nothing is recorded, and what was typed comes back after the sign-in, free to change", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  page.on("dialog", (d) => void d.accept());
  const { qty, send } = receiving(page);
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("4");
  await renewalRefused(page);
  await send.click();
  await expect(closedDialog(page)).toContainText("ولن يُقبل شيء من هذه الصفحة حتى تدخل من جديد", { timeout: 20_000 });
  await expect(closedDialog(page)).not.toContainText("ربما سُجّلت");
  expect(await noteCount(w)).toBe(0);
  await signInAgain(page, w);
  await page.reload();
  await expect(qty).toHaveValue("4", { timeout: 20_000 });
  await expect(qty).toBeEnabled();
  await hydrated(send);
  await qty.fill("3");
  await send.click();
  await expect.poll(() => stock(w), { timeout: 20_000 }).toEqual([3, 0]);
  expect(await noteCount(w)).toBe(1);
});

test("the answer is lost and the page reloaded, though all of the warehouse's goods came: the same request goes again; storage that cannot be read opens the form as ever", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const sent = await sentAndLost(page, w, invoice, "10");
  await page.reload();
  await comesBackLocked(page, "10");
  // by any way to the purchase: without naming a warehouse, and when that warehouse is chosen
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}`);
  await comesBackLocked(page, "10");
  await clickHydrated(receiving(page).send);
  await noteOpened(page);
  expect(sent).toHaveLength(2);
  expect(sent[1]).toEqual(sent[0]);
  expect([await noteCount(w), await stock(w)]).toEqual([1, [10, 0]]);
  // the other warehouse's form, with something broken under its key
  const user = (await w.db.auth.getUser()).data.user!.id;
  await page.evaluate((key) => window.sessionStorage.setItem(key, '{"lost":true,"body":{"lines":'), `mizan-receipt:${w.id}:${invoice}:${w.back}:${user}`);
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.back}`);
  await expect(receiving(page).qty).toHaveValue("6", { timeout: 20_000 });
  await expect(receiving(page).qty).toBeEnabled();
});

test("another member signs in on the device after a lost answer: the request is never sent in their name; they are told, and see what is truly left; it waits for its own", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(240_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const theirs = await storekeeper(page, browser, w);
  const mine = await page.context().cookies();
  const sent = await sentAndLost(page, w, invoice, "4");
  const { qty, send } = receiving(page);
  const told = page.getByTestId("receipt-other-member");
  await page.context().clearCookies({ name: /^sb-/ });
  await page.context().addCookies(theirs);
  await send.click();
  await expect(told).toContainText("لعضو آخر", { timeout: 20_000 });
  await expect(qty).toHaveValue("6", { timeout: 20_000 });
  await expect(qty).toBeEnabled();
  expect(await noteCount(w)).toBe(1);
  await page.reload();
  await expect(told).toContainText("لعضو آخر", { timeout: 20_000 });
  await expect(qty).toHaveValue("6");
  await hydrated(send);
  await qty.fill("5");
  await send.click();
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(2);
  expect(sent[2].requestId).not.toBe(sent[0].requestId);
  // the one who pressed comes back: the request is judged, and adds nothing
  await page.context().clearCookies({ name: /^sb-/ });
  await page.context().addCookies(mine);
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await comesBackLocked(page, "4");
  await clickHydrated(send);
  await noteOpened(page);
  expect(sent[3]).toEqual(sent[0]);
  expect([await noteCount(w), await stock(w)]).toEqual([2, [9, 0]]);
});

test("the person comes back to the page after the session ended, before any press: the page stays with what is typed, and the dialog says it", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const { qty, send } = receiving(page);
  const here = `/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`;
  await page.goto(here);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("4");
  await renewalRefused(page);
  await focusAgain(page);
  await expect(closedDialog(page)).toContainText("ولن يُقبل شيء من هذه الصفحة حتى تدخل من جديد", { timeout: 20_000 });
  await expect(closedDialog(page)).not.toContainText("ربما سُجّلت");
  await closedDialog(page).getByRole("button", { name: "ابقَ في الصفحة" }).click();
  await focusAgain(page);
  expect(page.url()).toContain(here);
  await expect(qty).toHaveValue("4");
  await signInAgain(page, w);
  await send.click();
  await expect.poll(() => stock(w), { timeout: 20_000 }).toEqual([4, 0]);
  expect(await noteCount(w)).toBe(1);
});

// ---------------------------------------------------------------- P2-20, 21, 22: one intention, one note, also when the request never arrived, in two tabs, and for the member who signs in since
/** The first press never reaches the server; the bodies as the page sent them. */
async function neverArrives(page: Page, w: World): Promise<SentNote[]> {
  const sent: SentNote[] = [];
  await page.route(`**/${w.id}/inventory/receipts/new**`, async (route) => {
    const r = route.request(), body = r.method() === "POST" ? r.postData() : null;
    if (!body?.includes('"requestId"')) return route.continue();
    sent.push((JSON.parse(body) as SentNote[])[0]);
    return sent.length > 1 ? route.continue() : route.abort();
  });
  return sent;
}

test("a request that never arrived, and the goods received by another note: it can be let go, also after a reload; what is left is shown, and the old request adds nothing should it still arrive", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  page.on("dialog", (d) => void d.accept());
  const sent = await neverArrives(page, w);
  const { qty, send } = receiving(page), drop = page.getByRole("button", { name: "تجاهل الطلب المحفوظ" });
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("4");
  await send.click();
  await expect(drop).toBeVisible({ timeout: 20_000 });
  expect(await noteCount(w)).toBe(0);
  await colleague(w, invoice, 4);
  await page.reload();
  await expect(qty).toHaveValue("4", { timeout: 20_000 });
  await expect(qty).toBeDisabled();
  await expect(drop).toBeVisible({ timeout: 20_000 });
  await clickHydrated(drop);
  await expect(qty).toHaveValue("6", { timeout: 20_000 }); // what is truly left
  await expect(qty).toBeEnabled();
  await expect(drop).toHaveCount(0);
  await qty.fill("5");
  await send.click();
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(2);
  expect(await stock(w)).toEqual([9, 0]);
  // the one that was let go comes at last, as it was: its id is taken
  const old = sent[0] as SentNote & { noteDate?: string };
  expect(sent[1].requestId).toBe(old.requestId);
  const line = must(await w.db.from("purchase_invoice_lines").select("id").eq("invoice_id", invoice).eq("warehouse_id", w.main).single(), "line") as { id: string };
  const late = await w.db.rpc("receipt_note_post", { p_company_id: w.id, p_note: { request_id: old.requestId, invoice_id: invoice, warehouse_id: w.main, lines: [{ invoice_line_id: line.id, qty: 1 }] } });
  expect(late.error?.message).toBe("VALIDATION_FAILED");
  expect([await noteCount(w), await stock(w)]).toEqual([2, [9, 0]]);
});

test("a request that was recorded cannot be let go, and a second tab makes no second note: it names the first; then what it sends is a request of its own", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  await sentAndLost(page, w, invoice, "4");
  await expect(page.getByText("لهذا الطلب إذناً مسجَّلاً: GRN-", { exact: false })).toContainText("أرز النيل: 4 حبة", { timeout: 20_000 });
  await expect(page.getByRole("button", { name: "تجاهل الطلب المحفوظ" })).toHaveCount(0);
  const tab = await page.context().newPage(), b = receiving(tab);
  const sent = await sentNotes(tab, w);
  await tab.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(b.qty).toHaveValue("6", { timeout: 20_000 });
  await expect(tab.getByTestId("receipt-held")).toBeVisible();
  await hydrated(b.send);
  await b.qty.fill("4");
  await b.send.click();
  await expect(tab.getByTestId("receipt-kept-recorded")).toContainText("GRN-", { timeout: 20_000 });
  expect([sent.length, await noteCount(w), await stock(w)]).toEqual([0, 1, [4, 0]]);
  await expect(b.qty).toHaveValue("4");
  await b.send.click();
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(2);
  // the first tab's request is judged at last, and adds nothing
  await page.bringToFront();
  await receiving(page).send.click();
  await noteOpened(page);
  expect([await noteCount(w), await stock(w)]).toEqual([2, [8, 0]]);
});

test("another member signs in, nothing was lost: it is said until the next request goes, and that one is recorded in their name", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(240_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  const theirs = await storekeeper(page, browser, w);
  const { qty, send } = receiving(page), told = page.getByTestId("receipt-switched");
  await page.goto(`/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("4");
  await page.context().clearCookies({ name: /^sb-/ });
  await page.context().addCookies(theirs);
  await send.click();
  await expect(told).toContainText("دخل عضو آخر على هذا الجهاز", { timeout: 20_000 });
  await page.waitForTimeout(3000); // the page was read again for the new member by now
  await expect(told).toBeVisible();
  await expect(qty).toHaveValue("4");
  expect(await noteCount(w)).toBe(0);
  await send.click();
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(1);
  const [note] = must(await w.db.from("receipt_notes").select("created_by").eq("company_id", w.id), "note") as { created_by: string }[];
  expect(note.created_by).not.toBe((await w.db.auth.getUser()).data.user!.id);
});

// ---------------------------------------------------------------- fix round 1 of the follow-up
/** The first tab's request of 4 never arrives; a second tab receives `other` under the same id. */
async function twoTabs(page: Page, w: World, invoice: string, other: string) {
  page.on("dialog", (d) => void d.accept());
  const sent = await neverArrives(page, w), here = `/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`;
  const { qty, send } = receiving(page);
  await page.goto(here);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("4");
  await send.click();
  await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible({ timeout: 20_000 });
  const tab = await page.context().newPage(), b = receiving(tab);
  await tab.goto(here);
  await expect(tab.getByTestId("receipt-held")).toBeVisible({ timeout: 20_000 });
  await hydrated(b.send);
  await b.qty.fill(other);
  await b.send.click();
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(1);
  await tab.close();
  return sent;
}

test("the server says that the request made a note of other content, and nothing more of the page arrives: the form locks and names the note at once; one note, until the person starts a new receipt", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  await page.route("**/api/inventory/receipts/request?**", (r) => r.fulfill({ status: 500, json: { ok: false, code: "UNKNOWN" } })); // nothing is known before the press
  const sent = await twoTabs(page, w, invoice, "3");
  await page.route("**/_next/static/chunks/**", () => {}); // a slow line: no part of the app arrives any more
  const { qty, send } = receiving(page), told = page.getByTestId("receipt-conflict");
  await send.click();
  await expect(told).toContainText("GRN-", { timeout: 20_000 });
  await expect(told).toContainText("لم يُسجَّل شيء بضغطتك");
  await expect(send).toBeDisabled();
  await expect(qty).toBeDisabled();
  await page.locator("form").filter({ has: send }).evaluate((f: HTMLFormElement) => f.requestSubmit()); // Enter in a field
  await page.waitForTimeout(2000);
  expect([sent.length, await noteCount(w), await stock(w)]).toEqual([2, 1, [3, 0]]);
  await page.getByRole("button", { name: "ابدأ استلاماً جديداً بالباقي" }).click();
  await expect(qty).toHaveValue("7", { timeout: 20_000 });
  await expect(qty).toBeEnabled();
  await qty.fill("2");
  await send.click();
  await expect.poll(() => noteCount(w), { timeout: 20_000 }).toBe(2);
  expect(sent[2].requestId).not.toBe(sent[0].requestId);
  expect(await stock(w)).toEqual([5, 0]);
});

test("another tab's quantities were recorded under the request: the first tab says which note and what is in it, not that its own were; the press opens that note", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  await twoTabs(page, w, invoice, "6");
  const said = page.getByText("لهذا الطلب إذناً مسجَّلاً: GRN-", { exact: false });
  await expect(said).toContainText("أرز النيل: 6 حبة", { timeout: 20_000 }); // the tab that stood open is told too
  await page.reload();
  await expect(said).toContainText("أرز النيل: 6 حبة", { timeout: 20_000 });
  await expect(page.getByText("طلبك هذا سُجّل", { exact: false })).toHaveCount(0);
  await expect(receiving(page).qty).toHaveValue("4");
  await clickHydrated(receiving(page).send);
  await noteOpened(page);
  await expect(page.getByText("يختلف عمّا في هذا الإذن", { exact: false })).toBeVisible();
  expect([await noteCount(w), await stock(w)]).toEqual([1, [6, 0]]);
});

test("a request let go in one warehouse lends its id to no other: each warehouse's note goes under its own, and neither is named for the other", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w);
  page.on("dialog", (d) => void d.accept());
  const sent = await neverArrives(page, w), here = `/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`;
  const { qty, send } = receiving(page);
  await page.goto(here);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("4");
  await send.click();
  await page.getByRole("button", { name: "تجاهل الطلب المحفوظ" }).click({ timeout: 20_000 });
  await expect(qty).toBeEnabled({ timeout: 20_000 });
  await (await openOptions(selectField(page.locator("#main"), "المخزن الذي يُستلم فيه"))).getByRole("option", { name: "مخزن الخلف" }).click();
  await expect(qty).toHaveValue("6");
  await send.click();
  await expect.poll(() => stock(w), { timeout: 20_000 }).toEqual([0, 6]);
  expect(sent[1].requestId).not.toBe(sent[0].requestId);
  // the first warehouse still holds its own id, and nothing was recorded under it
  await page.goto(here);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await qty.fill("4");
  await send.click();
  await expect.poll(() => stock(w), { timeout: 20_000 }).toEqual([4, 6]);
  expect([sent[2].requestId, sent[2].warehouseId]).toEqual([sent[0].requestId, w.main]);
  await expect(page.getByTestId("receipt-kept-recorded")).toHaveCount(0);
});

/** No part of the app arrives but those the page's own HTML names. */
async function onlyItsOwnParts(page: Page, url: string) {
  const html = await (await page.request.get(url)).text();
  await page.route("**/_next/static/chunks/**", (r) => (html.includes(r.request().url().split("/").pop()!.split("?")[0]) ? r.continue() : undefined));
}

test("on a phone over a slow line, over a held request too: the warehouse is named and can be chosen whenever the button can be pressed", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w), here = `/${w.id}/inventory/receipts/new?invoice=${invoice}`;
  await page.setViewportSize({ width: 360, height: 760 });
  await neverArrives(page, w);
  await page.goto(`${here}&warehouse=${w.main}`);
  await clickHydrated(receiving(page).send);
  await expect(page.getByText("لم يصل جواب الخادم", { exact: false })).toBeVisible({ timeout: 20_000 });
  await expect(page.getByText(/المخزن الذي يُستلم فيه: .*الرئيسي/)).toBeVisible();
  const tab = await page.context().newPage(), b = receiving(tab);
  await tab.setViewportSize({ width: 360, height: 760 });
  await onlyItsOwnParts(tab, `${here}&warehouse=${w.main}`);
  await tab.goto(`${here}&warehouse=${w.main}`);
  await expect(tab.getByTestId("receipt-held")).toBeVisible({ timeout: 20_000 });
  await expect(b.send).toBeEnabled();
  const picker = tab.getByRole("combobox", { name: "المخزن الذي يُستلم فيه" });
  await expect(picker).toHaveValue(/الرئيسي/, { timeout: 3_000 });
  expect(await tab.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)).toBeLessThanOrEqual(0);
  await tab.goto(here); // none named: the first choice is there too
  await expect(tab.getByTestId("receive-nothing")).toContainText("اختر المخزن", { timeout: 20_000 });
  await expect(picker).toBeVisible({ timeout: 3_000 });
});

test("the server's refusal is said at once, whatever has not arrived of the page", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w), here = `/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`;
  await onlyItsOwnParts(page, here);
  const { qty, send } = receiving(page);
  await page.goto(here);
  await expect(qty).toHaveValue("10", { timeout: 20_000 });
  await hydrated(send);
  await colleague(w, invoice, 3);
  await send.click();
  await expect(page.getByTestId("receipt-refusal")).toContainText("أرز النيل", { timeout: 5_000 });
  await expect(send).toBeEnabled();
  expect(await noteCount(w)).toBe(1);
});

test("reloaded over a slow line with a kept request: until it is back the form says so and the button is off; when its part cannot be had it says that, and the button tries again", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(180_000);
  const w = await world(page);
  const invoice = await boughtLater(w), here = `/${w.id}/inventory/receipts/new?invoice=${invoice}&warehouse=${w.main}`;
  const sent = await sentAndLost(page, w, invoice, "4");
  const html = await (await page.request.get(here)).text();
  const late: (() => Promise<void>)[] = [];
  let mode: "hold" | "fail" | "go" = "hold";
  await page.route("**/_next/static/chunks/**", (r) => {
    if (mode === "go" || html.includes(r.request().url().split("/").pop()!.split("?")[0])) return r.continue();
    if (mode === "fail") return r.abort();
    late.push(() => r.continue().catch(() => {}));
  });
  const { qty, send } = receiving(page), said = page.getByTestId("receipt-restoring");
  await page.reload();
  await expect(said).toContainText("جارٍ استعادته", { timeout: 20_000 });
  await expect(send).toBeDisabled();
  await expect(qty).toBeDisabled();
  mode = "go";
  for (const go of late) await go();
  await comesBackLocked(page, "4");
  await expect(said).toHaveCount(0);
  await expect(send).toBeEnabled();
  mode = "fail";
  await page.reload();
  await expect(said).toContainText("لم نستطع استعادته", { timeout: 20_000 });
  await expect(qty).toBeDisabled();
  await expect(send).toBeEnabled();
  mode = "go";
  await send.click();
  await comesBackLocked(page, "4");
  expect([sent.length, await noteCount(w)]).toEqual([1, 1]);
});
