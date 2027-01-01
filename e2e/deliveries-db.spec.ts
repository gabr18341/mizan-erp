import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, joinByInvite, probeSupabase } from "./support";
import { expectNotice } from "./notice";

// Deliveries (T012) against a real database (CI: local stack; elsewhere it names why it skips): a sale delivered later from two warehouses, a note, the
// storekeeper's report, a reversal, the rest cancelled, and the figures of every screen on the way.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const [LOCAL, DOMAIN] = (process.env.E2E_EMAIL ?? "e2e@mizan.test").split("@");
const testEmail = (tag: string) => `${LOCAL}+e2e-${tag}${stamp()}@${DOMAIN}`;
let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });
const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => { if (r.error) throw new Error(`${what}: ${r.error.message}`); return r.data; };

type World = { id: string; db: SupabaseClient; code: string; main: string; back: string; customer: { id: string; code: string; name: string } };
/** An owner, one branch with two warehouses, an item sold at 5,000 (cost 3,000) with 100 in one and 50 in the other, a credit customer. */
async function world(page: Page): Promise<World> {
  const email = testEmail("delivery-owner");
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
  const wh = must(await db.from("warehouses").select("id,code,branch_id").eq("company_id", id).eq("kind", "normal").single(), "warehouse") as { id: string; code: string; branch_id: string };
  must(await db.rpc("warehouse_upsert", { p_company_id: id, p_warehouse: { code: "BACK", name_ar: "مخزن الخلف", branch_id: wh.branch_id } }), "warehouse_upsert");
  const back = must(await db.from("warehouses").select("id").eq("company_id", id).eq("code", "BACK").single(), "back") as { id: string };
  const unit = must(await db.from("units").select("id").eq("company_id", id).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await db.from("price_lists").select("id").eq("company_id", id).eq("is_default", true).single(), "price list") as { id: string };
  const code = `DLV${stamp().slice(-6)}`;
  must(await db.rpc("item_upsert", { p_company_id: id, p_item: { code, name_ar: "أرز النيل", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }] } }), "item_upsert");
  must(await db.rpc("opening_stock_apply", { p_company_id: id, p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "100", unit_cost: "3000" }, { warehouse_code: "BACK", item_code: code, unit: "حبة", qty: "50", unit_cost: "3000" }] }), "opening");
  const c = must(await db.rpc("customer_upsert", { p_company_id: id, p_customer: { name: "محمد أحمد", currency: "SDG", credit_limit: 1000000, payment_terms_days: 30 } }), "customer_upsert") as { id: string };
  return { id, db, code, main: wh.id, back: back.id, customer: must(await db.from("customers").select("id,code,name").eq("id", c.id).single(), "customer") as World["customer"] };
}

test("sold 20 from two warehouses, delivered in parts, reversed, the rest cancelled; the storekeeper sees no price", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await world(page);
  const waiting = page.getByTestId(/^undelivered-INV/);

  // the sale: later, 12 from the invoice's warehouse and 8 from the other (picked again after the first line was moved)
  await page.goto(`/${w.id}/sales/new`);
  await pickOption(selectField(page, "العميل"), w.customer.code, w.customer.name);
  await page.getByLabel("التسليم", { exact: true }).selectOption("later");
  const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
  const qty = page.getByLabel("الكمية أرز النيل", { exact: true });
  await picker.fill(w.code);
  await picker.press("Enter");
  await expect(qty).toHaveCount(1);
  await qty.fill("8");
  await expect(page.getByTestId("line-available")).toHaveText("100", { timeout: 15_000 });
  await page.getByLabel("مخزن أرز النيل").selectOption(w.back);
  await expect(page.getByTestId("line-available")).toHaveText("50", { timeout: 15_000 });
  await picker.fill(w.code);
  await picker.press("Enter");
  await expect(qty).toHaveCount(2);
  await qty.last().fill("12");
  await expect(page.getByTestId("sale-total")).toContainText("100,000");
  await page.getByRole("combobox", { name: "طريقة الدفع" }).selectOption("credit");
  await clickHydrated(page.getByRole("button", { name: "اعتمد البيع" }));
  await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}/, { timeout: 20_000 });
  const invoice = /invoices\/([0-9a-f-]{36})/.exec(page.url())![1];
  await expect(page.getByTestId("invoice-delivery")).toHaveText("لم تُسلَّم");

  // the three figures
  const item = (must(await w.db.from("items").select("id").eq("company_id", w.id).eq("code", w.code).single(), "item") as { id: string }).id;
  await page.goto(`/${w.id}/inventory/items/${item}`);
  await expect(page.getByTestId("item-stock-total")).toContainText("150", { timeout: 20_000 });
  await expect(page.getByTestId("item-stock-reserved")).toHaveText(["8", "12"]);
  await page.goto(`/${w.id}/inventory/items`);
  await expect(page.getByTestId("item-available")).toHaveText("130", { timeout: 20_000 });

  // a storekeeper delivers 5 of the 12, from the report; no price and no link to the invoice
  const email = testEmail("delivery-store");
  await page.goto(`/${w.id}/settings/members`);
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("الدور").selectOption("storekeeper");
  await page.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await page.getByRole("button", { name: "أرسل الدعوة" }).click();
  const store = await (await browser.newContext()).newPage();
  await joinByInvite(store, await page.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue(), PASSWORD);
  await expect(store.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  await store.goto(`/${w.id}/inventory/deliveries?warehouse=${w.main}`);
  await expect(store.getByTestId(/^undelivered-INV/)).toHaveCount(1, { timeout: 20_000 });
  // read once the row can be read (it is in the page before it is shown), and without what holds zeros by itself: the numbers of documents, and the item's code, made of the clock
  await expect(store.locator("#main")).toContainText("أرز النيل", { timeout: 20_000, useInnerText: true });
  const read = (await store.locator("#main").innerText()).replaceAll(w.code, "#").replace(/[A-Z]{2,}[-\u2011][A-Z]+[-\u2011]\d{6}/g, "#");
  expect(read).toContain("أرز النيل");
  expect(read).not.toMatch(/[0-9],?000/);
  await expect(store.getByRole("link", { name: /INV/ })).toHaveCount(0);
  await store.getByRole("link", { name: "سلِّم", exact: true }).click();
  await expect(store.getByText("لم تُسدَّد هذه الفاتورة بالكامل")).toBeVisible({ timeout: 20_000 });
  await store.getByLabel(/الكمية المسلَّمة/).fill("5");
  await store.getByLabel("اسم المستلم (اختياري)").fill("عثمان");
  await clickHydrated(store.getByRole("button", { name: "سلِّم وأصدر الإذن" }));
  await expect(store).toHaveURL(/\/inventory\/deliveries\/[0-9a-f-]{36}/, { timeout: 20_000 });
  await expectNotice(store, "success", "صدر إذن التسليم");
  await expectNotice(store, "warning", "لم تُسدَّد هذه الفاتورة بالكامل.");
  await expect(store.getByRole("heading", { level: 1 })).toContainText(/DN-/);
  await expect(store.getByTestId(`line-${w.code}`)).toContainText("7"); // what is left

  // the owner: the invoice says 5 of 20; the note, its paper, the register, the Excel file
  await page.goto(`/${w.id}/sales/invoices/${invoice}`);
  await expect(page.getByTestId("invoice-delivery")).toHaveText("سُلِّمت جزئياً (5 من 20)", { timeout: 20_000 });
  await expect(page.getByRole("link", { name: /^DN-/ })).toHaveCount(1, { timeout: 20_000 });
  await page.goto(`/${w.id}/sales/invoices?tab=undelivered`);
  await expect(page.getByTestId(/^invoice-INV/)).toHaveCount(1, { timeout: 20_000 });
  await page.goto(`/${w.id}/inventory/slips?source=delivery_note`);
  await expect(page.getByTestId(/^slip-delivery_note/)).toHaveCount(1, { timeout: 20_000 });
  const csv = await (await page.request.get(`/api/inventory/deliveries/export?company=${w.id}`)).text();
  expect(csv.trim().split("\r\n")).toHaveLength(3);

  // the rest of that warehouse too, then that note reversed: 7 wait again
  await page.goto(`/${w.id}/inventory/deliveries/new?invoice=${invoice}&warehouse=${w.main}`);
  await expect(page.getByLabel(/الكمية المسلَّمة/)).toHaveValue("7", { timeout: 20_000 });
  await clickHydrated(page.getByRole("button", { name: "سلِّم وأصدر الإذن" }));
  await expect(page).toHaveURL(/\/inventory\/deliveries\/[0-9a-f-]{36}/, { timeout: 20_000 });
  await page.goto(`/${w.id}/inventory/deliveries/print?invoice=${invoice}`);
  await expect(page.getByTestId("slip-paper")).toHaveCount(2, { timeout: 20_000 });
  await page.goBack();
  await clickHydrated(page.getByRole("button", { name: "اعكس الإذن" }));
  await page.getByRole("dialog").getByLabel("سبب العكس").fill("رجعت السيارة");
  await page.getByRole("dialog").getByRole("button", { name: "اعكس الإذن" }).click();
  await expect(page.getByRole("dialog")).toBeHidden({ timeout: 20_000 }); // recorded: until then the reason found below is the one in its own box
  await expect(page.getByText(/رجعت السيارة/)).toBeVisible({ timeout: 20_000 });
  await page.goto(`/${w.id}/inventory/deliveries`);
  await expect(waiting).toHaveCount(2, { timeout: 20_000 });

  // 2 of the 5 come back, then all that waits is cancelled: 15 at 5,000
  await page.goto(`/${w.id}/sales/invoices/${invoice}/return`);
  await page.getByLabel("الكمية المرتجعة أرز النيل").fill("2");
  await clickHydrated(page.getByRole("button", { name: "سجّل المرتجع" }));
  await expect(page).toHaveURL(/\/sales\/returns\/[0-9a-f-]{36}/, { timeout: 20_000 });
  await page.goto(`/${w.id}/sales/invoices/${invoice}/cancel-rest`);
  await expect(page.getByText("75,000")).toBeVisible({ timeout: 20_000 });
  await clickHydrated(page.getByRole("button", { name: "ألغِ ما لم يُسلَّم" }));
  await expect(page).toHaveURL(/\/sales\/returns\/[0-9a-f-]{36}/, { timeout: 20_000 });
  await expect(page.getByRole("heading", { level: 1 })).toContainText("إلغاء ما لم يُسلَّم");
  await page.goto(`/${w.id}/inventory/deliveries`);
  await expect(page.getByText("لا مبيعات تنتظر التسليم.")).toBeVisible({ timeout: 20_000 });
  await page.goto(`/${w.id}/sales/invoices/${invoice}`);
  await expect(page.getByTestId("invoice-delivery")).toHaveText("سُلِّمت", { timeout: 20_000 });

  // the books: nothing is held for a customer, 150 - 5 + 2 are in the warehouses
  const held = must(await w.db.from("stock_reserved").select("qty").eq("company_id", w.id).gt("qty", 0), "reserved") as unknown[];
  expect(held).toEqual([]);
  const stock = must(await w.db.from("stock_balances").select("qty").eq("company_id", w.id), "balances") as { qty: number }[];
  expect(stock.reduce((s, r) => s + Number(r.qty), 0)).toBe(147);
});

test("a line of a price quote names its warehouse, and the sale it becomes sells it from there", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(120_000);
  const w = await world(page);
  await page.goto(`/${w.id}/sales/quotes/new`);
  await pickOption(selectField(page, "العميل"), w.customer.code, w.customer.name);
  const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
  await picker.fill(w.code);
  await picker.press("Enter");
  await page.getByLabel("مخزن أرز النيل").selectOption(w.back);
  await clickHydrated(page.getByRole("button", { name: "احفظ العرض" }));
  await expect(page).toHaveURL(/\/sales\/quotes\/[0-9a-f-]{36}/, { timeout: 20_000 });
  await page.getByRole("button", { name: "قبله العميل" }).click();
  await expect(page.getByText("مقبول").first()).toBeVisible({ timeout: 20_000 });
  await page.getByRole("button", { name: "حوّله إلى فاتورة" }).click();
  await expect(page).toHaveURL(/\/sales\/new\?draft=[0-9a-f-]{36}$/, { timeout: 20_000 });
  await expect(page.getByLabel("مخزن أرز النيل")).toHaveValue(w.back, { timeout: 20_000 });
  await expect(page.getByTestId("line-available")).toHaveText("50", { timeout: 15_000 });
  const line = must(await w.db.from("sales_invoice_lines").select("warehouse_id").eq("company_id", w.id).single(), "line") as { warehouse_id: string };
  expect(line.warehouse_id).toBe(w.back);
});
