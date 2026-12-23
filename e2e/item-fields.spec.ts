import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T009 B against a real database (CI: local stack; elsewhere it names why it skips): an item's optional fields typed on its form and read back; its picture,
// drawn here in the browser, made small, kept and removed; the default units, the marks «for sale» and «bought» and the lowest price where a line is written;
// the customs code and the load on an order's paper and link; the brand filter of the list and of a report; the import. The till is in pos-offline.spec.ts.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const emailOf = (tag: string) => { const [local, domain] = E2E_EMAIL.split("@"); return `${local}+e2e-${tag}${stamp()}@${domain}`; };

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });

const must = <T,>(r: { data: T; error: { message: string; details?: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message} ${r.error.details ?? ""}`);
  return r.data;
};
type Id = { id: string };
type World = { companyId: string; base: string; db: SupabaseClient; rpc: (name: string, args: object) => Promise<Id>; one: (table: string, cols: string, where: object) => Promise<Id & Record<string, unknown>> };

async function world(page: Page): Promise<World> {
  const email = emailOf("items");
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
    companyId, base: `/${companyId}`, db,
    rpc: async (name, args) => must(await db.rpc(name, { p_company_id: companyId, ...args }), name) as Id,
    one: async (table, cols, where) => must(await db.from(table).select(cols).eq("company_id", companyId).match(where as Record<string, unknown>).limit(1).single(), table) as unknown as Id & Record<string, unknown>,
  };
}
type Item = { id: string; code: string; name: string; piece: string; carton: string; wh: string; branch: string };
/** An item at 5,000 a piece and 55,000 a carton of 12, with 100 pieces in stock. */
async function item(w: World, name: string, over: object = {}): Promise<Item> {
  const wh = await w.one("warehouses", "id,branch_id,code", { kind: "normal" }), piece = await w.one("units", "id", { name_ar: "حبة" }), carton = await w.one("units", "id", { name_ar: "كرتونة" }), list = await w.one("price_lists", "id", { is_default: true });
  const code = `ITF${stamp().slice(-6)}`;
  const it = await w.rpc("item_upsert", { p_item: { code, name_ar: name, kind: "stock", base_unit_id: piece.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: piece.id, factor: 1 }, { unit_id: carton.id, factor: 12 }], prices: [{ price_list_id: list.id, unit_id: piece.id, price: 5000 }, { price_list_id: list.id, unit_id: carton.id, price: 55000 }] } });
  if (Object.keys(over).length > 0) await w.rpc("item_upsert", { p_item: { id: it.id, ...over } });
  await w.rpc("opening_stock_apply", { p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "100", unit_cost: "3000" }] });
  return { id: it.id, code, name, piece: piece.id, carton: carton.id, wh: wh.id, branch: wh.branch_id as string };
}
const seen = (page: Page, label: string | RegExp): Locator => page.getByLabel(label, { exact: typeof label === "string" }).filter({ visible: true });
const saveItem = async (page: Page) => {
  await clickHydrated(page.getByRole("button", { name: "احفظ الصنف" }));
  await expect(page.getByText("حُفظ الصنف")).toBeVisible({ timeout: 20_000 });
};
/** A picture this test draws: a coloured frame of 1200 x 900. */
const drawing = (page: Page, colour: string) => page.evaluate((c) => {
  const el = document.createElement("canvas");
  el.width = 1200; el.height = 900;
  const g = el.getContext("2d")!;
  g.fillStyle = c; g.fillRect(0, 0, 1200, 900);
  g.fillStyle = "#fff"; g.fillRect(200, 150, 800, 600);
  return el.toDataURL("image/png").split(",")[1];
}, colour);
/** Types a code in the page's item search and takes it with Enter, as a scanner does. */
async function scanItem(page: Page, code: string) {
  const picker = page.getByRole("combobox", { name: /^(ابحث عن صنف أو امسح الباركود|أضف صنفاً \(الاسم أو الكود أو الباركود\))$/ });
  await picker.fill(code);
  await picker.press("Enter");
}

test.describe("item fields (T009)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("every field typed on the form, read back, filtered by the brand and exported; the picture made small, shown, replaced and removed", async ({ page }) => {
    test.setTimeout(150_000);
    const w = await world(page);
    const it = await item(w, "أرز النيل");
    await item(w, "صنف بلا علامة");
    await w.rpc("supplier_upsert", { p_supplier: { name: "مصنع قوانغتشو", supplier_kind: "imported", country: "CN" } });
    await page.goto(`${w.base}/inventory/items/${it.id}`);
    await seen(page, "وحدة البيع الافتراضية").selectOption({ label: "كرتونة" });
    await seen(page, "وحدة الشراء الافتراضية").selectOption({ label: "كرتونة" });
    await seen(page, /^أدنى سعر بيع/).fill("4600");
    await seen(page, "كمية إعادة الطلب").fill("48");
    await pickOption(selectField(page, "المورد المفضل"), "مصنع قوانغتشو");
    await seen(page, "العلامة التجارية").fill("كنار");
    await seen(page, /^رمز HS/).fill("1006.30");
    await seen(page, "الوزن (كجم)").fill("1.25");
    await seen(page, "الحجم (م³)").fill("0.002");
    await seen(page, "الوصف").fill("أرز أبيض طويل الحبة");
    await saveItem(page);
    const row = () => w.one("items", "id,sale_unit_id,purchase_unit_id,min_sale_price,reorder_qty,brand,hs_code,weight_kg,volume_m3,description,image_path,thumb_path", { id: it.id });
    expect(await row()).toMatchObject({ sale_unit_id: it.carton, purchase_unit_id: it.carton, min_sale_price: 4600, reorder_qty: 48, brand: "كنار", hs_code: "100630", weight_kg: 1.25, volume_m3: 0.002, description: "أرز أبيض طويل الحبة", image_path: null });
    await page.reload();
    await expect(seen(page, /^أدنى سعر بيع/)).toHaveValue("4600");
    await expect(seen(page, "العلامة التجارية")).toHaveValue("كنار");

    // the picture
    const pick = async (colour: string) => {
      const field = page.getByLabel(/^(أضف صورة|غيّر الصورة)/);
      await expect(field).toBeEnabled({ timeout: 20_000 });
      await field.setInputFiles({ name: "photo.png", mimeType: "image/png", buffer: Buffer.from(await drawing(page, colour), "base64") });
      await expect(page.getByText("حُفظت الصورة")).toBeVisible({ timeout: 30_000 });
    };
    // the network is away: said at once, the field stays on, and the same picture is sent when it is back
    await expect(page.getByLabel(/^أضف صورة/)).toBeEnabled({ timeout: 20_000 });
    const away = Buffer.from(await drawing(page, "#8a1c1c"), "base64");
    await page.context().setOffline(true);
    await page.getByLabel(/^أضف صورة/).setInputFiles({ name: "photo.png", mimeType: "image/png", buffer: away });
    const again = page.getByRole("button", { name: "أرسلها مرة أخرى" });
    await expect(again).toBeVisible({ timeout: 20_000 });
    await expect(page.getByLabel(/^أضف صورة/)).toBeEnabled();
    await page.context().setOffline(false);
    await again.click();
    await expect(page.getByText("حُفظت الصورة")).toBeVisible({ timeout: 30_000 });
    await page.reload();
    await pick("#c9a227");
    await expect(page.getByTestId("item-image")).toHaveAttribute("data-state", "image", { timeout: 20_000 });
    const first = await row();
    expect(first.image_path).toMatch(new RegExp(`^${w.companyId}/items/${it.id}/`));
    const small = must(await w.db.storage.from("item-images").download(first.thumb_path as string), "thumbnail");
    expect(small!.size).toBeLessThan(20_000);
    await page.reload();
    await pick("#1f6f78");
    expect((await row()).image_path).not.toBe(first.image_path);

    // the list of its brand, with the picture; the file of the same filter
    await page.goto(`${w.base}/inventory/items?brand=${encodeURIComponent("كنار")}`);
    await expect(page.getByRole("link", { name: "أرز النيل" })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole("link", { name: "صنف بلا علامة" })).toHaveCount(0);
    await expect(page.locator('.mz-thumb[data-state="image"]').filter({ visible: true }).first()).toBeVisible({ timeout: 20_000 });
    const file = await (await page.request.get(`/api/inventory/items/export?company=${w.companyId}&brand=${encodeURIComponent("كنار")}`)).text();
    expect(file).toContain("كرتونة,كرتونة,نعم,نعم,4600,48");
    expect(file).toContain('كنار,="100630",1.25,0.002');
    expect(file).not.toContain("صنف بلا علامة");
    // a stock report of that brand
    await page.goto(`${w.base}/inventory/reports/balances?brand=${encodeURIComponent("كنار")}`);
    await expect(page.getByRole("cell", { name: /أرز النيل/ }).first()).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole("cell", { name: /صنف بلا علامة/ })).toHaveCount(0);

    await page.goto(`${w.base}/inventory/items/${it.id}`);
    await clickHydrated(page.getByRole("button", { name: "أزل الصورة" }));
    await page.getByRole("button", { name: "نعم، أزلها" }).click();
    await expect(page.getByText("أُزيلت الصورة")).toBeVisible({ timeout: 20_000 });
    expect(await row()).toMatchObject({ image_path: null, thumb_path: null });
  });

  test("a sale starts in the default unit; below the lowest price it says so, and the owner's own right posts it; an item not for sale is named and refused", async ({ page }) => {
    test.setTimeout(120_000);
    const w = await world(page);
    const it = await item(w, "أرز النيل");
    await w.rpc("item_upsert", { p_item: { id: it.id, sale_unit_id: it.carton, min_sale_price: 4600 } }); // a carton: 55,200, above its price of 55,000
    const off = await item(w, "صنف موقوف عن البيع", { is_sellable: false });
    await page.goto(`${w.base}/sales/new`);
    await scanItem(page, it.code);
    await expect(page.getByTestId("below-min")).toContainText("55,200", { timeout: 20_000 });
    await expect(page.getByTestId("below-min")).toContainText("كرتونة");
    await scanItem(page, off.code);
    await expect(page.getByText(/صنف موقوف عن البيع.*ليس للبيع/)).toBeVisible({ timeout: 20_000 });

    // the database's own answer, whatever a screen does
    const cust = await w.rpc("customer_upsert", { p_customer: { name: "زبون", currency: "SDG" } });
    const unit = async (i: Item, u: string) => (await w.one("item_units", "id", { item_id: i.id, unit_id: u })).id;
    const draft = async (i: Item, u: string, price: number) => w.db.rpc("sales_invoice_save_draft", { p_company_id: w.companyId, p_invoice: { request_id: crypto.randomUUID(), warehouse_id: i.wh, customer_id: cust.id,
      lines: [{ item_id: i.id, item_unit_id: await unit(i, u), qty: 1, unit_price: price }], payments: [{ method: "cash", amount: price, currency: "SDG" }] } });
    expect((await draft(off, off.piece, 5000)).error?.message).toContain("VALIDATION_FAILED");
    const low = must(await draft(it, it.carton, 55000), "draft") as Id & { warnings: { code: string }[] };
    expect(low.warnings.map((x) => x.code)).toContain("BELOW_MIN_PRICE");
    await w.rpc("sales_invoice_post", { p_invoice_id: low.id });
    expect((await w.one("sales_invoices", "id,status", { id: low.id })).status).toBe("posted");
  });

  test("an order in the default purchase unit, not of an item that is not bought; the customs code and the load on its paper and link, and on a transfer's", async ({ page }) => {
    test.setTimeout(120_000);
    const w = await world(page);
    const it = await item(w, "أرز النيل", { hs_code: "100630", weight_kg: 1.25, volume_m3: 0.002 });
    await w.rpc("item_upsert", { p_item: { id: it.id, purchase_unit_id: it.carton } });
    const off = await item(w, "صنف لا يُشترى", { is_purchasable: false });
    const plain = await item(w, "سكر النيل");
    const supplier = await w.rpc("supplier_upsert", { p_supplier: { name: "مصنع قوانغتشو", supplier_kind: "imported", country: "CN" } });
    await page.goto(`${w.base}/purchases/orders/new`);
    await scanItem(page, it.code);
    await expect(page.getByText("أرز النيل").filter({ visible: true }).first()).toBeVisible({ timeout: 20_000 });
    await expect(page.locator(`select:has(option[value="${it.carton}"])`).filter({ visible: true }).first()).toHaveValue(it.carton);
    await scanItem(page, off.code);
    await expect(page.getByText(/صنف لا يُشترى.*غير قابل للشراء/).filter({ visible: true }).first()).toBeVisible({ timeout: 20_000 });

    const order = await w.rpc("purchase_order_save", { p_order: { warehouse_id: it.wh, supplier_id: supplier.id, order_date: new Date().toISOString().slice(0, 10),
      lines: [{ item_id: it.id, unit_id: it.carton, qty: 2 }, { item_id: plain.id, unit_id: plain.piece, qty: 1 }] } });
    const paper = page.locator("article.mz-pd");
    const load = async () => (await paper.locator("dt").evaluateAll((dts) => dts.map((d) => `${d.textContent?.trim()}: ${d.nextElementSibling?.textContent?.trim()}`))).filter((r) => /^(الوزن|الحجم)/.test(r));
    await page.goto(`${w.base}/purchases/orders/${order.id}`);
    await expect(paper).toContainText("100630", { timeout: 20_000 });
    expect(await load()).toEqual([expect.stringContaining("الوزن الكلي: 30 كجم"), expect.stringContaining("الحجم الكلي: 0.048 م³")]);
    const token = must(await w.db.rpc("share_link_create", { p_company_id: w.companyId, p_doc_type: "purchase_order", p_doc_id: order.id }), "share") as unknown as string;
    await page.goto(`/share/${token}`);
    await expect(paper).toContainText("100630", { timeout: 20_000 });
    expect((await load()).join()).toContain("بلا الأصناف التي لم يُسجَّل لها");

    const second = await w.rpc("warehouse_upsert", { p_warehouse: { branch_id: it.branch, code: "WH2", name_ar: "مخزن الخلف" } });
    const transfer = await w.rpc("stock_transfer_save_draft", { p_transfer: { source_warehouse_id: it.wh, dest_warehouse_id: second.id, lines: [{ item_id: it.id, unit_id: it.piece, qty: 8 }] } });
    await page.goto(`${w.base}/inventory/transfers/${transfer.id}`);
    await expect(paper).toHaveCount(1, { timeout: 20_000 });
    expect(await load()).toEqual(["الوزن الكلي: 10 كجم", "الحجم الكلي: 0.016 م³"]);
  });

  test("another company's member neither reads nor writes a picture, and an item takes only its own", async ({ page, browser }) => {
    const w = await world(page);
    const it = await item(w, "أرز النيل");
    const path = `${w.companyId}/items/${it.id}/${crypto.randomUUID()}.png`;
    const png = Buffer.from(await drawing(page, "#c9a227"), "base64");
    must(await w.db.storage.from("item-images").upload(path, png, { contentType: "image/png" }), "upload");
    const other = await (await browser.newContext()).newPage();
    const x = await world(other);
    expect((await x.db.storage.from("item-images").download(path)).error).not.toBeNull();
    expect((await x.db.storage.from("item-images").upload(`${w.companyId}/items/${it.id}/${crypto.randomUUID()}.png`, png, { contentType: "image/png" })).error).not.toBeNull();
    expect((await other.request.post("/api/pos/item-thumbs", { data: { company: w.companyId, paths: [path] } }).then((r) => r.json())).data).toEqual([]);
    expect((await page.request.post("/api/pos/item-thumbs", { data: { company: w.companyId, paths: [path] } }).then((r) => r.json())).data).toHaveLength(1);
    await other.context().close();
  });
});
