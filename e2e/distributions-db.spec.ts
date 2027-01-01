import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { PASSWORD, claimWorld, must, receiveSome, storekeeper } from "./claims-world";
import type { ClaimWorld } from "./claims-world";
import { INVENTORY_REPORTS } from "../src/lib/inventory/reports";
import { clickHydrated } from "./hydration";
import { SUPABASE_URL, dbSkipReason, probeSupabase, readBody } from "./support";

// Import expenses distributed over a shipment (T013 PR 4a) against a real database (CI: local stack; elsewhere it names why it skips): the accountant's note #000404 from the
// invoice and from the receipt note, a lost answer that is one document (post, edit, cancel), the year's warning, and a storekeeper who reads none of it.
let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });

type Rpc = (fn: string, args: Record<string, unknown>) => Promise<Record<string, unknown>>;
const rpcOf = (w: ClaimWorld): Rpc => async (fn, args) => must(await w.db.rpc(fn, { p_company_id: w.id, ...args }), fn) as Record<string, unknown>;
const today = () => new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format();
/** An expense by hand on an import account, against the capital: its journal's number. */
async function expense(w: ClaimWorld, code: string, amount: number, description = "مصروف الشحنة"): Promise<{ id: string; number: string }> {
  const rpc = rpcOf(w);
  const branch = must(await w.db.from("warehouses").select("branch_id").eq("id", w.warehouse).single(), "branch") as { branch_id: string };
  const accounts = must(await w.db.from("accounts").select("id,code").eq("company_id", w.id).in("code", [code, "3214"]), "accounts") as { id: string; code: string }[];
  const acc = (c: string) => accounts.find((a) => a.code === c)!.id;
  const d = await rpc("journal_save_draft", { p_entry: { branch_id: branch.branch_id, entry_date: today(), description, lines: [{ account_id: acc(code), debit: amount }, { account_id: acc("3214"), credit: amount }] } });
  const p = await rpc("journal_post", { p_entry_id: d.id });
  return { id: d.id as string, number: p.number as string };
}
/** Note #000404: A 100 at 50 and B 50 at 200, all arrived, and its four expenses. */
async function noteWorld(page: Page) {
  const w = await claimWorld(page), rpc = rpcOf(w);
  const list = must(await w.db.from("price_lists").select("id").eq("company_id", w.id).eq("is_default", true).single(), "price list") as { id: string };
  const item = async (name: string, code: string) => (await rpc("item_upsert", { p_item: { code, name_ar: name, kind: "stock", base_unit_id: w.unit, price_currency: "SDG", track_batches: false, is_weighed: false, units: [{ unit_id: w.unit, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: w.unit, price: 900 }] } })).id as string;
  const a = await item("صنف ألف", "NOTE-A"), b = await item("صنف باء", "NOTE-B");
  const line = (item_id: string, qty: number, unit_cost: number) => ({ item_id, unit_id: w.unit, qty, unit_cost, warehouse_id: null });
  const d = await rpc("purchase_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.warehouse, supplier_id: w.supplier, receipt_mode: "later", lines: [line(a, 100, 50), line(b, 50, 200)] } });
  await rpc("purchase_invoice_post", { p_invoice_id: d.id, p_request_id: crypto.randomUUID() });
  const lines = must(await w.db.from("purchase_invoice_lines").select("id").eq("invoice_id", d.id as string).order("line_no"), "lines") as { id: string }[];
  const note = await rpc("receipt_note_post", { p_note: { request_id: crypto.randomUUID(), invoice_id: d.id, warehouse_id: w.warehouse, lines: [{ invoice_line_id: lines[0].id, qty: 100 }, { invoice_line_id: lines[1].id, qty: 50 }] } });
  const spent = { customs: await expense(w, "5121", 2852.25), clearance: await expense(w, "5123", 639.4), port: await expense(w, "5125", 12968.34), carriage: await expense(w, "5126", 16.32) };
  return { ...w, invoice: d.id as string, a, b, note: note.id as string, spent };
}
type Read = { number: string; status: string; amount_base: number; inventory_amount: number }[];
/** The distributions of the invoice as the server reads them. */
async function distributions(w: ClaimWorld): Promise<Read> {
  const r = await rpcOf(w)("expense_distributions_read", { p_filters: { invoice_id: w.invoice } });
  return (r.rows as Record<string, unknown>[]).map((d) => ({ number: String(d.number), status: String(d.status), amount_base: Number(d.amount), inventory_amount: Number(d.inventory) }));
}
const stockValue = async (w: ClaimWorld, item: string) => Number((must(await w.db.from("item_costs").select("stock_value_base").eq("item_id", item).single(), "cost") as { stock_value_base: number }).stock_value_base);
const invoicePage = (w: ClaimWorld) => `/${w.id}/purchases/invoices/${w.invoice}`;
const windowOf = (page: Page) => page.getByRole("dialog", { name: "توزيع مصاريف على الشحنة" });
async function choose(dialog: Locator, page: Page, number: string) {
  const pick = dialog.getByRole("combobox", { name: "أضف مصروفًا" });
  await expect(pick).toBeVisible({ timeout: 20_000 });
  await pick.fill(number);
  await page.getByRole("option").filter({ hasText: number }).first().click();
}
/** The next press reaches the server or does not, and its answer never comes back. */
async function lose(page: Page, w: ClaimWorld, arrives = true) {
  let done = false;
  await page.route(`**/${w.id}/purchases/**`, async (route) => {
    const r = route.request();
    if (done || r.method() !== "POST" || !r.postData()?.includes('"requestId"')) return route.fallback();
    done = true;
    if (arrives) await route.fetch();
    return route.abort();
  });
}

for (const from of ["invoice", "note"] as const) {
  test(`note #000404 from the ${from === "invoice" ? "invoice" : "receipt note"}: four expenses, each its own way, in one document; and the report is empty`, async ({ page }) => {
    test.skip(skipReason !== null, skipReason ?? "");
    test.setTimeout(300_000);
    const w = await noteWorld(page);
    await page.goto(`/${w.id}/purchases/unallocated`);
    await expect(page.getByTestId("unallocated-remaining")).toContainText("16,476.31", { timeout: 20_000 });
    await expect(page.getByTestId(`open-${w.spent.port.number}`)).toContainText("12,968.34");

    await page.goto(from === "invoice" ? invoicePage(w) : `/${w.id}/inventory/receipts/${w.note}`);
    await clickHydrated(page.getByRole("button", { name: "وزّع مصروفًا" }));
    const dialog = windowOf(page);
    for (const x of Object.values(w.spent)) await choose(dialog, page, x.number);
    for (const [code, basis] of [["5121", "quantity"], ["5125", "quantity"], ["5123", "value"], ["5126", "quantity"]]) await dialog.getByTestId(`source-${code}`).getByRole("combobox").selectOption(basis);
    await expect(dialog.getByTestId("distribution-total")).toContainText("16,476.31");
    await expect(dialog.getByTestId("share-1")).toContainText("15,771.07"); // what the accountant's sheet says, before it is sent
    await expect(dialog.getByTestId("share-2")).toContainText("15,705.24");
    await dialog.getByRole("button", { name: "سجّل التوزيع" }).click();
    await expect(page.getByTestId("distribution-saved")).toBeVisible({ timeout: 20_000 });
    const [d, ...others] = await distributions(w);
    expect(others).toEqual([]);
    expect([d.status, d.amount_base, d.inventory_amount]).toEqual(["posted", 16476.31, 16476.31]);
    expect([await stockValue(w, w.a), await stockValue(w, w.b)]).toEqual([15771.07, 15705.24]);
    await expect(page.getByTestId(`distribution-${d.number}`)).toContainText("16,476.31", { timeout: 20_000 });
    await expect(page.getByTestId(`distribution-${d.number}`)).toContainText(w.spent.customs.number);
    if (from === "note") await expect(page.getByTestId("shipment-expenses")).toContainText("16,476.31");

    // the expense's page says where it went, and is not cancelled under it
    await page.goto(`/${w.id}/accounting/journals/${w.spent.customs.id}`);
    await expect(page.locator("#main")).toContainText("2,852.25", { timeout: 20_000 });
    await expect(page.locator("#main")).toContainText(d.number);
    const refused = await w.db.rpc("journal_reverse", { p_company_id: w.id, p_entry_id: w.spent.customs.id, p_reason: "خطأ" });
    expect(refused.error?.details).toContain(d.number);
    await page.goto(`/${w.id}/purchases/unallocated`);
    await expect(page.locator("#main")).toContainText("لا مصروف استيراد ينتظر التوزيع.", { timeout: 20_000 });
  });
}

test("the answer is lost, the page reloaded, the same press: one distribution, one edit, one cancel", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await noteWorld(page), dialog = windowOf(page);
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByRole("button", { name: "وزّع مصروفًا" }));
  await choose(dialog, page, w.spent.customs.number);
  await lose(page, w);
  await dialog.getByRole("button", { name: "سجّل التوزيع" }).click();
  await expect(dialog.getByText("لن يُسجَّل مرتين", { exact: false })).toBeVisible({ timeout: 20_000 });
  await expect.poll(async () => (await distributions(w)).length, { timeout: 20_000 }).toBe(1);
  await page.reload();
  const first = (await distributions(w))[0].number;
  await expect(page.getByText(`سُجّلت (التوزيع ${first})`, { exact: false })).toBeVisible({ timeout: 20_000 });
  await clickHydrated(page.getByRole("button", { name: "وزّع مصروفًا" }));
  await expect(dialog.getByTestId("source-5121").getByRole("textbox")).toHaveValue("2852.25", { timeout: 20_000 });
  await expect(dialog.getByTestId("source-5121").getByRole("textbox")).toBeDisabled();
  await dialog.getByRole("button", { name: "سجّل التوزيع" }).click();
  await expect(dialog).toBeHidden({ timeout: 20_000 });
  expect((await distributions(w)).map((d) => [d.status, d.amount_base])).toEqual([["posted", 2852.25]]);

  // its edit: 2,000 of it; it never arrived, and after a reload the window shows what was sent
  await clickHydrated(page.getByTestId(`distribution-${first}`).getByRole("button", { name: "عدّل" }));
  const edit = page.getByRole("dialog", { name: `تعديل التوزيع ${first}` }), part = edit.getByTestId("source-5121").getByRole("textbox");
  await part.fill("2000");
  await edit.getByLabel("سبب التعديل").fill("الباقي لشحنة أخرى");
  await lose(page, w, false);
  await edit.getByRole("button", { name: "سجّل التعديل" }).click();
  await expect(edit.getByText("لن يُسجَّل مرتين", { exact: false })).toBeVisible({ timeout: 20_000 });
  await page.reload();
  await expect(page.getByText("وربما سُجّل التوزيع أو إلغاؤه", { exact: false })).toBeVisible({ timeout: 20_000 });
  await clickHydrated(page.getByTestId(`distribution-${first}`).getByRole("button", { name: "عدّل" }));
  await expect(part).toHaveValue("2000", { timeout: 20_000 });
  await expect(part).toBeDisabled();
  // now it arrives and its answer is lost; the same press again is the same edit
  await lose(page, w);
  await edit.getByRole("button", { name: "سجّل التعديل" }).click();
  await expect.poll(async () => (await distributions(w)).length, { timeout: 20_000 }).toBe(2);
  await expect(edit.getByText("لن يُسجَّل مرتين", { exact: false })).toBeVisible({ timeout: 20_000 });
  const second = (await distributions(w)).find((d) => d.status === "posted")!.number;
  await page.reload(); // the page says by which number it was recorded: the new one, not the one it took back
  await expect(page.getByText(`سُجّلت (التوزيع ${second})`, { exact: false })).toBeVisible({ timeout: 20_000 });
  await expect(page.getByTestId(`distribution-${first}`)).toContainText(second);
  await expect(page.getByTestId(`distribution-${first}`).getByRole("button", { name: "عدّل" })).toHaveCount(0);
  await clickHydrated(page.getByRole("button", { name: "حسنًا" }));
  expect((await distributions(w)).map((d) => `${d.status} ${d.amount_base}`).sort()).toEqual(["cancelled 2852.25", "posted 2000"]);

  // and its cancel, likewise
  await clickHydrated(page.getByTestId(`distribution-${second}`).getByRole("button", { name: "ألغِ التوزيع" }));
  const undo = page.getByRole("dialog", { name: `إلغاء التوزيع ${second}` });
  await undo.getByLabel("السبب").fill("سُجّل خطأ");
  await lose(page, w, false);
  await undo.getByRole("button", { name: "ألغِ التوزيع" }).click();
  await expect(undo.getByText("لن يُسجَّل مرتين", { exact: false })).toBeVisible({ timeout: 20_000 });
  await page.reload();
  await clickHydrated(page.getByTestId(`distribution-${second}`).getByRole("button", { name: "ألغِ التوزيع" }));
  await expect(undo.getByLabel("السبب")).toHaveValue("سُجّل خطأ", { timeout: 20_000 });
  await lose(page, w);
  await undo.getByRole("button", { name: "ألغِ التوزيع" }).click();
  await expect.poll(async () => (await distributions(w)).filter((d) => d.status === "posted").length, { timeout: 20_000 }).toBe(0);
  await expect(undo.getByText("لن يُسجَّل مرتين", { exact: false })).toBeVisible({ timeout: 20_000 });
  await undo.getByRole("button", { name: "ألغِ التوزيع" }).click(); // the same press again
  await expect(undo).toBeHidden({ timeout: 20_000 });
  expect((await distributions(w)).length).toBe(2);
  expect(await stockValue(w, w.a)).toBe(5000);
  await page.goto(`/${w.id}/purchases/unallocated`);
  await expect(page.getByTestId("unallocated-remaining")).toContainText("16,476.31", { timeout: 20_000 });
});

test("before the year is closed the page says what was not distributed of it, and closes it all the same", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await claimWorld(page), rpc = rpcOf(w);
  await expense(w, "5121", 2852.25);
  const periods = must(await w.db.from("fiscal_periods").select("id,status,start_date").eq("company_id", w.id).eq("status", "open").order("start_date"), "periods") as { id: string; start_date: string }[];
  for (const p of periods.filter((x) => x.start_date.slice(0, 4) === today().slice(0, 4))) await rpc("fiscal_period_close", { p_period_id: p.id });
  await page.goto(`/${w.id}/accounting/periods`);
  const close = page.getByRole("button", { name: "إقفال السنة" }).and(page.locator(":enabled")).first();
  await clickHydrated(close);
  const dialog = page.getByRole("dialog", { name: "إقفال السنة" });
  await expect(dialog.getByTestId("year-import-warning")).toContainText("2,852.25", { timeout: 20_000 });
  await expect(dialog.getByTestId("year-import-warning")).toContainText("إن أقفلت الآن");
  await expect(dialog.getByRole("link", { name: "افتح التقرير" })).toHaveAttribute("href", /\/purchases\/unallocated/);
  await dialog.getByRole("button", { name: "إقفال السنة" }).click();
  await expect(dialog).toBeHidden({ timeout: 20_000 });
  // it still waits, in the report
  await page.goto(`/${w.id}/purchases/unallocated`);
  await expect(page.getByTestId("unallocated-remaining")).toContainText("2,852.25", { timeout: 20_000 });
});

test("the storekeeper sees nowhere an expense, a distribution, an amount of it or a link to it", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await claimWorld(page), rpc = rpcOf(w);
  const note = await receiveSome(w);
  const spent = await expense(w, "5121", 7433.19, "جمارك سرية");
  const line = must(await w.db.from("journal_lines").select("id").eq("entry_id", spent.id).gt("debit", 0).single(), "line") as { id: string };
  const left = await expense(w, "5125", 5821.47, "ميناء سرية");
  const d = await rpc("expense_distribution_post", { p_distribution: { request_id: crypto.randomUUID(), invoice_id: w.invoice, notes: "ملاحظة توزيع سرية", sources: [{ journal_line_id: line.id, basis: "quantity" }] } });
  const { keeper, email } = await storekeeper(page, browser, w);

  const planted = [...[7433.19, 5821.47, 3716.6, 3716.59].flatMap((n) => [String(n), n.toLocaleString("en-US")]), String(d.number), String(d.id), "EXD-", spent.number, left.number, "جمارك سرية", "ميناء سرية", "ملاحظة توزيع سرية"];
  // the interface's own sentences are in the dictionary every page brings: they are looked for in what is drawn
  const drawn = ["وزّع مصروفًا", "المصاريف الموزعة", "مصاريف استيراد غير موزعة"];
  const met: string[] = [];
  const search = (where: string, text: string) => { for (const p of planted) if (text.includes(p)) met.push(`${where}: ${p}`); };
  const look = async (where: string, p: Page) => { const text = await p.locator("body").innerText(); for (const x of drawn) if (text.includes(x)) met.push(`${where}: ${x}`); };
  // the search finds them where they are: on the owner's page of the purchase, and in the report
  await page.goto(invoicePage(w));
  await expect(page.getByTestId(`distribution-${d.number}`)).toBeVisible({ timeout: 20_000 });
  search("the owner", await page.content());
  await look("the owner", page);
  await page.goto(`/${w.id}/purchases/unallocated`);
  await expect(page.getByTestId(`open-${left.number}`)).toBeVisible({ timeout: 20_000 });
  search("the owner", await page.content());
  await look("the owner", page);
  expect(met.map((m) => m.replace("the owner: ", ""))).toEqual(expect.arrayContaining(["7,433.19", "5,821.47", String(d.number), spent.number, left.number, "ميناء سرية", "ملاحظة توزيع سرية", "وزّع مصروفًا", "المصاريف الموزعة", "مصاريف استيراد غير موزعة"]));
  met.length = 0;

  const answers: Promise<{ url: string; text: string; unreadable: boolean }>[] = [];
  keeper.on("response", (r) => { if (r.ok() && /text|json|x-component/.test(r.headers()["content-type"] ?? "") && !/_next\/static/.test(r.url())) answers.push(readBody(r, keeper.context(), { strict: true })); });
  for (const path of ["", "/search?q=EXD", "/inventory", "/inventory/receipts", `/inventory/receipts/${note}`, `/inventory/receipts/print?invoice=${w.invoice}`, `/inventory/receipts/new?invoice=${w.invoice}`, "/inventory/items", `/inventory/items/${w.rice}`, "/inventory/slips",
    "/inventory/counts", "/inventory/deliveries", "/inventory/reports", ...INVENTORY_REPORTS.map((r) => `/inventory/reports/${r}`), "/purchases", "/purchases/unallocated", "/purchases/claims", `/purchases/invoices/${w.invoice}`, "/accounting", `/accounting/journals/${spent.id}`, "/accounting/periods", "/accounting/accounts", "/expense", "/settings/audit"]) {
    await keeper.goto(`/${w.id}${path}`);
    await expect(keeper.locator("body")).toBeVisible({ timeout: 20_000 });
    await keeper.waitForLoadState("networkidle");
    search(path, await keeper.content());
    await look(path, keeper);
    await expect(keeper.locator('a[href*="/purchases/unallocated"]'), path).toHaveCount(0);
  }
  for (const f of ["inventory/receipts/export?", "inventory/slips/export?", "inventory/items/export?", ...INVENTORY_REPORTS.map((r) => `inventory/reports/${r}?format=csv&`), "purchases/export/invoices?"]) search(f, await (await keeper.request.get(`/api/${f}company=${w.id}`)).text());
  const read = await Promise.all(answers);
  expect(read.length).toBeGreaterThan(10);
  expect(read.filter((a) => a.unreadable).map((a) => a.url)).toEqual([]);
  for (const a of read) search(a.url, a.text);
  expect(met).toEqual([]);

  // and from the server itself
  const own = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  expect((await own.auth.signInWithPassword({ email, password: PASSWORD })).error).toBeNull();
  for (const [fn, args] of [["expense_distributions_read", { p_filters: { invoice_id: w.invoice } }], ["report_unallocated_import_expenses", { p_filters: {} }], ["expense_distribution_cancel", { p_distribution_id: d.id, p_reason: "x", p_request_id: crypto.randomUUID() }],
    ["expense_distribution_post", { p_distribution: { request_id: crypto.randomUUID(), invoice_id: w.invoice, sources: [{ journal_line_id: line.id, basis: "value" }] } }]] as const) {
    const r = await own.rpc(fn, { p_company_id: w.id, ...args });
    expect(r.error?.message, fn).toBe("INSUFFICIENT_PERMISSION");
  }
});

test("on a phone nothing of it scrolls sideways", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(240_000);
  const w = await noteWorld(page);
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByRole("button", { name: "وزّع مصروفًا" }));
  const dialog = windowOf(page);
  await choose(dialog, page, w.spent.customs.number);
  await choose(dialog, page, w.spent.port.number);
  expect(await dialog.evaluate((d) => d.scrollWidth - d.clientWidth)).toBeLessThanOrEqual(0);
  await dialog.getByRole("button", { name: "سجّل التوزيع" }).click();
  await expect(page.getByTestId("distribution-saved")).toBeVisible({ timeout: 20_000 });
  for (const path of [`/purchases/invoices/${w.invoice}`, `/inventory/receipts/${w.note}`, "/purchases/unallocated", "/accounting/periods", `/accounting/journals/${w.spent.customs.id}`]) {
    await page.goto(`/${w.id}${path}`);
    await expect(page.locator("#main h1").first()).toBeVisible({ timeout: 20_000 });
    expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), path).toBeLessThanOrEqual(0);
  }
});
