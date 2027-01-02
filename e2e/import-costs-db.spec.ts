import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { PASSWORD, claimWorld, must, storekeeper } from "./claims-world";
import type { ClaimWorld } from "./claims-world";
import { SUPABASE_URL, dbSkipReason, probeSupabase, readBody } from "./support";

// What a shipment cost, and the reports (T013 PR 5b), against a real database (CI: local stack; elsewhere it names why it skips): the sheet with a refused and an accepted claim, its print and its file;
// the supplier's own invoice paper, which says nothing of it; an expense after the sale in item profitability, on the item card and in the tab «الاستيراد»; a phone; a storekeeper who reads none of it.
let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });
const today = () => new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format();
const rpc = async (w: ClaimWorld, fn: string, args: Record<string, unknown>) => must(await w.db.rpc(fn, { p_company_id: w.id, ...args }), fn) as Record<string, unknown>;
const main = (page: Page) => page.locator("#main");

/** An expense on the account of international freight, paid by a journal: the id of its line, and the entry's number. */
async function expense(w: ClaimWorld, amount: number) {
  const branch = must(await w.db.from("warehouses").select("branch_id").eq("id", w.warehouse).single(), "branch") as { branch_id: string };
  const accounts = must(await w.db.from("accounts").select("id,code").eq("company_id", w.id).in("code", ["5122", "3214"]), "accounts") as { id: string; code: string }[], acc = (c: string) => accounts.find((a) => a.code === c)!.id;
  const e = await rpc(w, "journal_save_draft", { p_entry: { branch_id: branch.branch_id, entry_date: today(), description: "ناقل سري", lines: [{ account_id: acc("5122"), debit: amount }, { account_id: acc("3214"), credit: amount }] } });
  const number = (await rpc(w, "journal_post", { p_entry_id: e.id })).number as string;
  return { number, line: (must(await w.db.from("journal_lines").select("id").eq("entry_id", e.id as string).eq("account_id", acc("5122")).single(), "expense") as { id: string }).id };
}
const distribute = (w: ClaimWorld, invoice: string, line: string) => rpc(w, "expense_distribution_post", { p_distribution: { request_id: crypto.randomUUID(), invoice_id: invoice, sources: [{ journal_line_id: line, basis: "quantity" }] } });
/** 50 at 40 dollars under CIF at 2,500, 1,868,000 of freight over them by quantity, 48 arrived. */
async function importWorld(page: Page): Promise<ClaimWorld & { entry: string }> {
  const w = await claimWorld(page);
  const supplier = (await rpc(w, "supplier_upsert", { p_supplier: { name: "مصنع التصدير", currency: "USD" } })).id as string;
  const d = await rpc(w, "purchase_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.warehouse, supplier_id: supplier, exchange_rate: 2500, receipt_mode: "later", lines: [{ item_id: w.rice, unit_id: w.unit, qty: 50, unit_cost: 40, warehouse_id: null }] } });
  const posted = await rpc(w, "purchase_invoice_post", { p_invoice_id: d.id, p_request_id: crypto.randomUUID() });
  must(await w.db.rpc("purchase_import_set", { p_company_id: w.id, p_invoice_id: d.id, p_import: { is_import: true, incoterm: "CIF" } }), "import");
  const line = must(await w.db.from("purchase_invoice_lines").select("id").eq("invoice_id", d.id as string).single(), "line") as { id: string }, e = await expense(w, 1868000);
  await distribute(w, d.id as string, e.line);
  await rpc(w, "receipt_note_post", { p_note: { request_id: crypto.randomUUID(), invoice_id: d.id, warehouse_id: w.warehouse, lines: [{ invoice_line_id: line.id, qty: 48 }] } });
  return { ...w, supplier, invoice: d.id as string, number: posted.number as string, lines: [line.id], entry: e.number };
}
const claim = (w: ClaimWorld, o: Record<string, unknown>) => rpc(w, "purchase_claim_post", { p_claim: { request_id: crypto.randomUUID(), invoice_id: w.invoice, lines: [{ invoice_line_id: w.lines[0], qty: 1, reason: "missing" }], ...o } });
const sideways = (page: Page) => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);

test("the sheet: one claim refused, one accepted with its freight; its paper, its file; the invoice's own paper says nothing of it", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await importWorld(page);
  await claim(w, { outcome: "rejected" });                             // 100,000 of goods; its 37,360 of freight goes onto the other 49
  await claim(w, { outcome: "accepted", includes_expenses: true });    // 100,000 + 38,122.45 off the shipment; he is asked for 55.25 dollars, 138,125
  await page.goto(`/${w.id}/purchases/invoices/${w.invoice}`);
  await page.getByRole("link", { name: "تكلفة الشحنة" }).click();
  await expect(page).toHaveURL(new RegExp(`/purchases/invoices/${w.invoice}/cost`), { timeout: 20_000 });
  const sum = (k: string) => page.getByTestId(`cost-sum-${k}`);
  await expect(sum("kept")).toContainText("6,629,877.55", { timeout: 20_000 });
  await expect(sum("claimsAccepted")).toContainText("138,125");
  await expect(sum("lost")).toContainText("100,000");
  await expect(sum("claimsRefused")).toContainText("100,000");
  await expect(sum("cents")).toContainText("-2.55");
  await expect(sum("claimsOpen")).toHaveCount(0);
  await expect(page.getByTestId("cost-all")).toContainText("6,868,000");
  await expect(main(page)).toContainText("138,122.45");                // one unit: 6,629,877.55 / 48
  await expect(main(page)).toContainText("شحن دولي");

  await page.emulateMedia({ media: "print" });
  const paper = await main(page).innerText();
  for (const has of ["ورقة داخلية: فيها تكلفة البضاعة", "تكلفة شحنة", "6,629,877.55", "138,122.45", "منها ما رفضه المورد"]) expect(paper, has).toContain(has);
  await page.emulateMedia({ media: "screen" });
  const file = await page.request.get(`/api/purchases/export/import-costs?company=${w.id}&invoice=${w.invoice}`), text = await file.text();
  expect(file.status()).toBe(200);
  for (const has of ["شحن دولي", "6629877.55", "138122.449", "ورقة داخلية: فيها تكلفة البضاعة"]) expect(text, has).toContain(has);
  expect(file.headers()["content-disposition"]).toMatch(/import-costs-\d{4}-\d{2}-\d{2}\.csv/);

  // the supplier's invoice as it is printed
  await page.goto(`/${w.id}/purchases/invoices/${w.invoice}`);
  await expect(page.getByTestId("pinv-total")).toBeVisible({ timeout: 20_000 });
  await page.emulateMedia({ media: "print" });
  const his = await main(page).innerText();
  expect(his).toContain(w.number);
  for (const never of ["6,629,877.55", "138,122.45", "1,868,000", "138,125", "تكلفة الشحنة", "شحن دولي", "ناقل سري", "ورقة داخلية"]) expect(his, never).not.toContain(never);
});

test("an expense after the sale: item profitability, the item card, and the tab by shipment", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await importWorld(page);
  const unit = must(await w.db.from("item_units").select("id").eq("item_id", w.rice).single(), "item unit") as { id: string }, customer = (await rpc(w, "customer_upsert", { p_customer: { name: "زبون", currency: "SDG" } })).id;
  const sale = await rpc(w, "sales_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.warehouse, customer_id: customer, lines: [{ item_id: w.rice, item_unit_id: unit.id, qty: 12, unit_price: 200000 }], payments: [{ method: "credit", amount: 2400000, currency: "SDG" }] } });
  await rpc(w, "sales_invoice_post", { p_invoice_id: sale.id });
  const late = await expense(w, 50000);
  await distribute(w, w.invoice, late.line);                           // 1,000 a unit: 2 on the way, 36 in stock, 12 sold
  await page.goto(`/${w.id}/sales/reports?group=profit`);
  await expect(main(page)).toContainText("منها 12,000 ج.س سُجّلت بعد خروج البضاعة", { timeout: 20_000 });
  await expect(main(page)).toContainText("1,660,320");                 // 12 at 137,360, and the 12,000
  const code = (must(await w.db.from("items").select("code").eq("id", w.rice).single(), "item") as { code: string }).code;
  await page.goto(`/${w.id}/inventory/reports/item-card?item=${code}`);
  const change = page.getByTestId("change-expense_distribution");
  await expect(change).toHaveCount(1, { timeout: 20_000 });
  for (const has of ["وُزّع مصروف EXD-", "36,000.00", "137,360", "138,360"]) await expect(change).toContainText(has);

  await expense(w, 777);                                               // and one that waits
  await page.goto(`/${w.id}/purchases/reports`);
  await page.getByRole("link", { name: "الاستيراد", exact: true }).click();
  await expect(page.getByTestId("imports-remaining")).toContainText("777", { timeout: 20_000 });
  await expect(page.getByTestId("imports-amount")).toContainText("1,918,777");
  await page.getByRole("combobox", { name: "اعرض حسب" }).selectOption("invoice");
  await page.getByRole("button", { name: "اعرض", exact: true }).last().click();
  await expect(page.getByTestId(`imports-by-${w.invoice}`)).toContainText("1,918,000", { timeout: 20_000 });
  await expect(page.getByTestId("imports-by-none")).toContainText("لم يُوزَّع بعد");
  const file = await (await page.request.get(`/api/purchases/export/import-expenses?company=${w.id}&by=invoice`)).text();
  for (const has of [`${w.number},1918000,1918000,0`, "لم يُوزَّع بعد,777,0,777", late.number]) expect(file, has).toContain(has);
  await page.getByTestId(`imports-by-${w.invoice}`).getByRole("link", { name: w.number }).click();
  await expect(page.getByTestId("cost-all")).toContainText("6,918,000", { timeout: 20_000 });

  await page.setViewportSize({ width: 390, height: 844 });
  for (const path of [`/purchases/invoices/${w.invoice}/cost`, "/purchases/reports?group=import&by=invoice", `/inventory/reports/item-card?item=${code}`]) {
    await page.goto(`/${w.id}${path}`);
    await page.waitForLoadState("networkidle");
    expect(await sideways(page), path).toBeLessThanOrEqual(0);
  }
});

test("the storekeeper: no page, no file and no answer holds an amount of it", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await importWorld(page);
  const { keeper, email } = await storekeeper(page, browser, w);
  const planted = ["6868000", "6,868,000", "1868000", "1,868,000", "137360", "137,360", "ناقل سري"], met: string[] = [], answers: Promise<{ url: string; text: string }>[] = [];
  keeper.on("response", (r) => { if (r.ok() && /text|json|x-component/.test(r.headers()["content-type"] ?? "") && !/_next\/static/.test(r.url())) answers.push(readBody(r, keeper.context(), { strict: true })); });
  const code = (must(await w.db.from("items").select("code").eq("id", w.rice).single(), "item") as { code: string }).code;
  for (const path of [`/purchases/invoices/${w.invoice}/cost`, "/purchases/reports?group=import", "/purchases/unallocated", "/sales/reports?group=profit", `/inventory/reports/item-card?item=${code}`]) {
    await keeper.goto(`/${w.id}${path}`);
    await keeper.waitForLoadState("networkidle");
  }
  await expect(keeper.getByText("تغيّر في التكلفة بلا حركة")).toHaveCount(0);
  const read = await Promise.all(answers);
  expect(read.length).toBeGreaterThan(4);
  for (const a of read) for (const p of planted) if (a.text.includes(p)) met.push(`${a.url}: ${p}`);
  expect(met).toEqual([]);
  for (const q of [`import-costs?company=${w.id}&invoice=${w.invoice}`, `import-expenses?company=${w.id}`]) expect((await keeper.request.get(`/api/purchases/export/${q}`)).status(), q).toBe(403);
  const own = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  expect((await own.auth.signInWithPassword({ email, password: PASSWORD })).error).toBeNull();
  const real = await own.rpc("report_import_costs", { p_company_id: w.id, p_invoice_id: w.invoice }), none = await own.rpc("report_import_costs", { p_company_id: w.id, p_invoice_id: crypto.randomUUID() });
  expect(real.error?.message).toBe("INSUFFICIENT_PERMISSION");
  expect({ ...none.error }).toEqual({ ...real.error });
  expect((await own.rpc("report_import_expenses", { p_company_id: w.id })).error?.message).toBe("INSUFFICIENT_PERMISSION");
});
