import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { expectNotice } from "./notice";
import { pickOption, selectField } from "./search-select";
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

type World = { id: string; db: SupabaseClient; code: string; item: string; unit: string; main: string; back: string; supplier: { id: string; code: string; name: string } };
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
  return { id, db, code, item: item.id, unit: unit.id, main: wh.id, back: back.id, supplier };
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
