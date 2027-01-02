import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { PASSWORD, claimWorld, must, receiveSome, storekeeper } from "./claims-world";
import type { ClaimWorld } from "./claims-world";
import { clickHydrated } from "./hydration";
import { SUPABASE_URL, dbSkipReason, probeSupabase, readBody } from "./support";

// An import's expense recorded from the distribution window and from the report (T013 PR 4b) against a real database (CI: local stack; elsewhere it names why it skips): paid from a box,
// or a supplier's bill with tax; distributed, paid, in the tax report; a lost answer that is one document (bill, voucher, cancel); a phone; and a storekeeper who reads none of it.
let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });
const today = () => new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format();
const rpc = async (w: ClaimWorld, fn: string, args: Record<string, unknown>) => must(await w.db.rpc(fn, { p_company_id: w.id, ...args }), fn) as Record<string, unknown>;
type World = ClaimWorld & { branch: string; box: string; agent: string };
/** The purchase half arrived, a full box, and an agent who is paid after 10 days. */
async function world(page: Page): Promise<World> {
  const w = await claimWorld(page);
  await receiveSome(w);
  const box = must(await w.db.from("cash_accounts").select("id,branch_id,account_id").eq("company_id", w.id).eq("currency", "SDG").eq("kind", "cash").limit(1).single(), "box") as { id: string; branch_id: string; account_id: string };
  const capital = must(await w.db.from("accounts").select("id").eq("company_id", w.id).eq("code", "3214").single(), "capital") as { id: string };
  const d = await rpc(w, "journal_save_draft", { p_entry: { branch_id: box.branch_id, entry_date: today(), description: "رأس المال", lines: [{ account_id: box.account_id, debit: 1000000 }, { account_id: capital.id, credit: 1000000 }] } });
  await rpc(w, "journal_post", { p_entry_id: d.id });
  const agent = (await rpc(w, "supplier_upsert", { p_supplier: { name: "وكيل الشحن", currency: "SDG", payment_terms_days: 10 } })).id as string;
  return { ...w, branch: box.branch_id, box: box.id, agent };
}
const bills = async (w: World) => must(await w.db.from("purchase_expenses").select("id,number,status,amount,tax_amount,due_date").eq("company_id", w.id).order("created_at"), "bills") as { id: string; number: string; status: string; amount: number; tax_amount: number; due_date: string | null }[];
const spent = async (w: World) => must(await w.db.from("vouchers").select("id,number,status,amount").eq("company_id", w.id).eq("type", "expense").order("created_at"), "vouchers") as { id: string; number: string; status: string; amount: number }[];
const standing = async (w: World) => ((await rpc(w, "expense_distributions_read", { p_filters: { invoice_id: w.invoice } })).rows as { number: string; status: string; amount: number }[]).filter((d) => d.status === "posted");
const invoicePage = (w: World) => `/${w.id}/purchases/invoices/${w.invoice}`;
const windowOf = (page: Page) => page.getByRole("dialog", { name: "توزيع مصاريف على الشحنة" });
const partOf = (dialog: Locator) => dialog.getByTestId("new-expense");
async function openPart(page: Page): Promise<Locator> {
  await clickHydrated(page.getByRole("button", { name: "وزّع مصروفًا" }));
  await windowOf(page).getByRole("button", { name: "سجّل مصروفًا جديدًا" }).click({ timeout: 20_000 });
  const part = partOf(windowOf(page));
  await expect(part.getByLabel("النوع", { exact: true })).toBeVisible({ timeout: 20_000 });
  return part;
}
/** the kind, by the account's own name */
async function kind(w: World, scope: Locator, code: string) {
  const a = must(await w.db.from("accounts").select("id").eq("company_id", w.id).eq("code", code).single(), "account") as { id: string };
  await scope.getByLabel("النوع", { exact: true }).selectOption(a.id);
}
async function onAgent(page: Page, scope: Locator, amount: string, tax: string | null) {
  await scope.getByText("على حساب مورد").click();
  const pick = scope.getByRole("combobox", { name: "المورد" });
  await pick.fill("وكيل الشحن");
  await page.getByRole("option").filter({ hasText: "وكيل الشحن" }).first().click();
  await scope.getByLabel("المبلغ قبل الضريبة", { exact: false }).fill(amount);
  if (tax !== null) { await scope.getByLabel("في الفاتورة ضريبة").check(); await scope.getByLabel("مبلغ الضريبة", { exact: false }).fill(tax); }
}
async function fromBox(w: World, scope: Locator, amount: string) {
  await scope.getByText("من خزينة أو بنك").click();
  await scope.getByLabel("الخزينة أو البنك").selectOption(w.box);
  await scope.getByLabel("المبلغ المدفوع", { exact: false }).fill(amount);
}
/** The next press reaches the server and its answer never comes back. */
async function lose(page: Page, w: World) {
  let done = false;
  await page.route(`**/${w.id}/purchases/**`, async (route) => {
    const r = route.request();
    if (done || r.method() !== "POST" || !r.postData()?.includes('"requestId"')) return route.fallback();
    done = true;
    await route.fetch();
    return route.abort();
  });
}

test("from the window: one paid from a box, and a bill with tax; distributed, paid, in the tax report; then undone from the last to the first", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await world(page), dialog = windowOf(page);
  await page.goto(invoicePage(w));
  let part = await openPart(page);
  await kind(w, part, "5122");
  await fromBox(w, part, "400");
  await expect(dialog.getByRole("button", { name: "سجّل التوزيع" })).toBeDisabled(); // it waits until this part is closed
  await part.getByRole("button", { name: "سجّل المصروف وأضفه للتوزيع" }).click();
  await expect(dialog.getByTestId("source-5122")).toContainText("مصاريف استيراد غير موزعة", { timeout: 20_000 });
  const [voucher] = await spent(w);
  expect([voucher.status, Number(voucher.amount)]).toEqual(["posted", 400]);

  await dialog.getByRole("button", { name: "سجّل مصروفًا جديدًا" }).click();
  part = partOf(dialog);
  await kind(w, part, "5121");
  await part.getByText("على حساب مورد").click();
  await expect(part.getByLabel("في الفاتورة ضريبة")).toHaveCount(0); // the customs' own tax is in their amount
  await kind(w, part, "5123");
  await onAgent(page, part, "300", "51");
  await expect(part.getByTestId("new-expense-totals")).toContainText("351");
  await part.getByLabel("رقم فاتورة المورد").fill("AG-77");
  await part.getByLabel("البيان").fill("بيان داخلي");
  await part.getByRole("button", { name: "سجّل المصروف وأضفه للتوزيع" }).click();
  await expect(dialog.getByTestId("source-5123")).toBeVisible({ timeout: 20_000 });
  const [bill] = await bills(w);
  expect([Number(bill.amount), Number(bill.tax_amount)]).toEqual([300, 51]);
  await expect(dialog.getByTestId("distribution-total")).toContainText("700"); // the tax is not distributed
  // the description is for us: the report shows it and finds it; the supplier's statement, its paper and its file say the number and his own, as of an invoice
  const other = await page.context().newPage();
  await other.goto(`/${w.id}/purchases/unallocated?q=${encodeURIComponent("بيان داخلي")}`);
  await expect(other.locator("#main")).toContainText(`فاتورة مصروف ${bill.number} - AG-77 - بيان داخلي`, { timeout: 20_000 });
  await other.goto(`/${w.id}/purchases/suppliers/${w.agent}/statement`);
  await expect(other.locator("#main")).toContainText(`فاتورة مصروف ${bill.number} - AG-77`, { timeout: 20_000 });
  const file = await (await page.request.get(`/api/purchases/export/supplier-statement?company=${w.id}&supplier=${w.agent}`)).text();
  expect(file).toContain(`فاتورة مصروف ${bill.number} - AG-77`);
  const statement = await other.content();
  for (const text of [statement, file]) expect(text).not.toContain("بيان داخلي"); // nor in what the page carries with it
  for (const text of [await other.locator("#main").innerText(), file]) expect(text).not.toContain("تخليص"); // the kind
  await other.close();
  for (const code of ["5122", "5123"]) await dialog.getByTestId(`source-${code}`).getByRole("combobox").selectOption("quantity");
  await dialog.getByRole("button", { name: "سجّل التوزيع" }).click();
  await expect(page.getByTestId("distribution-saved")).toBeVisible({ timeout: 20_000 });
  const [d] = await standing(w);
  expect(Number(d.amount)).toBe(700);

  // its page: what is owed, where it went, and that it is held
  const billPage = `/${w.id}/purchases/expenses/${bill.id}`;
  await page.goto(billPage);
  await expect(page.getByTestId("bill-total")).toContainText("351", { timeout: 20_000 });
  await expect(page.getByTestId("distributed-note")).toContainText("300");
  await expect(page.getByTestId("bill-held")).toBeVisible();
  await expect(page.getByRole("button", { name: "ألغِ الفاتورة" })).toHaveCount(0);

  // paid: the form names it, and so does the payment
  await page.goto(`/${w.id}/purchases/payments/new?supplier=${w.agent}`);
  await expect(page.getByTestId(`debt-${bill.number}`)).toContainText(`فاتورة مصروف ${bill.number} AG-77`, { timeout: 20_000 });
  const line = must(await w.db.from("journal_lines").select("id,journal_entries!inner(source_type)").eq("company_id", w.id).eq("party_id", w.agent).eq("journal_entries.source_type", "purchase_expense").single(), "line") as { id: string };
  const paid = await rpc(w, "supplier_payment_post", { p_payment: { request_id: crypto.randomUUID(), supplier_id: w.agent, cash_account_id: w.box, currency: "SDG", amount: 351, allocations: [{ document_type: "supplier_credit", document_id: line.id, amount: 351 }] } });
  await page.goto(`/${w.id}/purchases/payments/${paid.id}`);
  await expect(page.locator("#main")).toContainText(bill.number, { timeout: 20_000 });
  await page.goto(billPage);
  await expect(page.getByTestId("bill-open")).toContainText("351", { timeout: 20_000 });
  const tax = await rpc(w, "report_tax", { p_filters: { from: today(), to: today() } });
  expect(JSON.stringify(tax)).toContain("51");

  // the cancel asks about the voucher, and says of the bill that it was paid
  await page.goto(invoicePage(w));
  await clickHydrated(page.getByTestId(`distribution-${d.number}`).getByRole("button", { name: "ألغِ التوزيع" }));
  const undo = page.getByRole("dialog", { name: `إلغاء التوزيع ${d.number}` });
  await expect(undo.getByText("سُدّد: يبقى.", { exact: false })).toBeVisible({ timeout: 20_000 });
  await expect(undo.getByTestId("cancel-body")).toContainText("وينتظر المصروف (");
  await expect(undo.getByTestId("then-cancelled")).toHaveCount(0);
  await undo.getByText("ألغِه أيضًا").click();
  await expect(undo.getByTestId("cancel-body")).toContainText("وما لا يُلغى من مصاريفه ينتظر التوزيع من جديد");
  await expect(undo.getByTestId("then-cancelled")).toContainText("يعود مبلغه إلى الخزينة أو البنك");
  await undo.getByLabel("السبب").fill("تجربة");
  await undo.getByRole("button", { name: "ألغِ التوزيع" }).click();
  await expect(undo).toBeHidden({ timeout: 20_000 });
  await expect.poll(async () => (await spent(w))[0].status, { timeout: 20_000 }).toBe("cancelled");
  expect((await bills(w))[0].status).toBe("posted");
});

test("«سدّد المورد» inside a bill or an invoice pays THAT one, though an older debt of the same supplier stands", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await world(page);
  await page.setViewportSize({ width: 390, height: 844 });
  const acc = must(await w.db.from("accounts").select("id").eq("company_id", w.id).eq("code", "5123").single(), "account") as { id: string };
  for (const amount of [500, 300]) await rpc(w, "import_expense_post", { p_expense: { request_id: crypto.randomUUID(), account_id: acc.id, currency: "SDG", amount, payee: { type: "supplier", supplier_id: w.agent, branch_id: w.branch } } });
  const bill = (await bills(w)).find((b) => Number(b.amount) === 300)!;
  const line = { item_id: w.rice, unit_id: w.unit, qty: 1, unit_cost: 75 };
  const draft = await rpc(w, "purchase_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id: w.warehouse, supplier_id: w.agent, lines: [line] } });
  const invoice = await rpc(w, "purchase_invoice_post", { p_invoice_id: draft.id, p_request_id: crypto.randomUUID() });
  for (const [path, number, owed] of [[`expenses/${bill.id}`, bill.number, "300.00"], [`invoices/${String(draft.id)}`, String(invoice.number), "75.00"]]) {
    await page.goto(`/${w.id}/purchases/${path}`);
    await clickHydrated(page.getByRole("link", { name: "سدّد المورد" }));
    await expect(page.getByLabel(/^المبلغ/)).toHaveValue(owed, { timeout: 20_000 });
    await expect(page.getByTestId(`debt-${number}`).getByRole("checkbox")).toBeChecked();
    await expect(page.getByRole("checkbox", { checked: true })).toHaveCount(1);
    expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)).toBeLessThanOrEqual(0);
    await page.getByRole("button", { name: "سدّد", exact: true }).click();
    await expect(page.getByTestId("payment-done")).toBeVisible({ timeout: 20_000 });
    await expect(page).not.toHaveURL(/debt=/);
    await expect(page.getByTestId(`debt-${number}`)).toHaveCount(0, { timeout: 20_000 }); // paid whole
  }
  const older = (await bills(w)).find((b) => Number(b.amount) === 500)!;
  await expect(page.getByTestId(`debt-${older.number}`)).toContainText("500");

  // the page kept alive: opened for it, left, 100 of it paid elsewhere, opened again from its page with no reload between
  await page.goto(`/${w.id}/purchases/expenses/${older.id}`);
  const pay = page.getByRole("link", { name: "سدّد المورد" }), amount = page.getByLabel(/^المبلغ/);
  await clickHydrated(pay);
  await expect(amount).toHaveValue("500.00", { timeout: 20_000 });
  await page.goBack();
  await expect(page.getByTestId("bill-open")).toBeVisible({ timeout: 20_000 });
  const entry = must(await w.db.from("purchase_expenses").select("journal_entry_id").eq("id", older.id).single(), "entry") as { journal_entry_id: string };
  const owing = must(await w.db.from("journal_lines").select("id").eq("entry_id", entry.journal_entry_id).eq("party_id", w.agent).single(), "line") as { id: string };
  await rpc(w, "supplier_payment_post", { p_payment: { request_id: crypto.randomUUID(), supplier_id: w.agent, cash_account_id: w.box, currency: "SDG", amount: 100, allocations: [{ document_type: "supplier_credit", document_id: owing.id, amount: 100 }] } });
  await pay.click();
  await expect(amount).toHaveValue("400.00", { timeout: 20_000 });
  await expect(page.getByTestId(`debt-${older.number}`)).toContainText("400");
  await expect(page.getByTestId("debt-refreshed")).toContainText("تغيّر الباقي على هذا الدين");
});

test("the answer is lost, the page reloaded, the same press: one bill, one voucher, one cancel", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await world(page), dialog = windowOf(page);
  const again = "لن يُسجَّل مرتين";
  // a bill, from the window
  await page.goto(invoicePage(w));
  let part = await openPart(page);
  await kind(w, part, "5123");
  await onAgent(page, part, "300", "51");
  await lose(page, w);
  await part.getByRole("button", { name: "سجّل المصروف وأضفه للتوزيع" }).click();
  await expect(part.getByText(again, { exact: false }).first()).toBeVisible({ timeout: 20_000 });
  await expect.poll(async () => (await bills(w)).length, { timeout: 20_000 }).toBe(1);
  await page.reload();
  await expect(page.getByText("ربما سُجّل المصروف", { exact: false })).toBeVisible({ timeout: 20_000 });
  await clickHydrated(page.getByRole("button", { name: "وزّع مصروفًا" }));
  part = partOf(dialog);
  await expect(part.getByLabel("المبلغ قبل الضريبة", { exact: false })).toHaveValue("300", { timeout: 20_000 });
  await expect(part.getByLabel("المبلغ قبل الضريبة", { exact: false })).toBeDisabled();
  await part.getByRole("button", { name: "سجّل المصروف وأضفه للتوزيع" }).click();
  await expect(dialog.getByTestId("source-5123")).toBeVisible({ timeout: 20_000 });
  expect((await bills(w)).length).toBe(1);

  // one paid from a box, from the report
  await page.goto(`/${w.id}/purchases/unallocated`);
  await clickHydrated(page.getByRole("button", { name: "سجّل مصروفًا" }));
  const form = page.getByRole("dialog", { name: "سجّل مصروفًا جديدًا" });
  await expect(form.getByLabel("النوع", { exact: true })).toBeVisible({ timeout: 20_000 });
  await kind(w, form, "5122");
  await fromBox(w, form, "400");
  await lose(page, w);
  await form.getByRole("button", { name: "سجّل المصروف" }).click();
  await expect(form.getByText(again, { exact: false }).first()).toBeVisible({ timeout: 20_000 });
  await expect.poll(async () => (await spent(w)).length, { timeout: 20_000 }).toBe(1);
  await page.reload();
  await clickHydrated(page.getByRole("button", { name: "سجّل مصروفًا" }));
  await expect(form.getByLabel("المبلغ المدفوع", { exact: false })).toHaveValue("400", { timeout: 20_000 });
  await form.getByRole("button", { name: "سجّل المصروف" }).click();
  const [v] = await spent(w);
  await expect(page.getByTestId("new-expense-saved").filter({ hasText: v.number })).toBeVisible({ timeout: 20_000 }); // the bill's own note may still stand beside it
  expect((await spent(w)).length).toBe(1);
  // the report lists an expense by its entry's number (4a), and its link opens the voucher
  const entry = must(await w.db.from("journal_entries").select("number").eq("company_id", w.id).eq("source_type", "voucher").eq("source_id", v.id).single(), "entry") as { number: string };
  const listed = page.getByTestId(`open-${entry.number}`);
  await expect(listed).toHaveCount(1, { timeout: 20_000 });
  await expect(listed.getByRole("link")).toHaveAttribute("href", new RegExp(`/accounting/vouchers/${v.id}`));

  // the bill's cancel
  const [bill] = await bills(w);
  await page.goto(`/${w.id}/purchases/expenses/${bill.id}`);
  await clickHydrated(page.getByRole("button", { name: "ألغِ الفاتورة" }));
  const undo = page.getByRole("dialog", { name: `إلغاء فاتورة المصروف ${bill.number}` });
  await undo.getByLabel("سبب الإلغاء").fill("سُجّلت خطأ");
  await lose(page, w);
  await undo.getByRole("button", { name: "ألغِ الفاتورة" }).click();
  await expect(undo.getByText("لن تُلغى مرتين", { exact: false })).toBeVisible({ timeout: 20_000 });
  await expect.poll(async () => (await bills(w))[0].status, { timeout: 20_000 }).toBe("cancelled");
  await page.reload(); // the page itself says it
  await expect(page.getByTestId("bill-cancelled-because")).toContainText("سُجّلت خطأ", { timeout: 20_000 });
  await expect(page.getByText("ربما أُلغيت", { exact: false })).toHaveCount(0);
  await expect(page.getByRole("button", { name: "ألغِ الفاتورة" })).toHaveCount(0);
});

test("the storekeeper: no button, no page, no number, no amount, and the server refuses", async ({ page, browser }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(300_000);
  const w = await world(page);
  const acc = must(await w.db.from("accounts").select("id").eq("company_id", w.id).eq("code", "5123").single(), "account") as { id: string };
  const body = (amount: number) => ({ request_id: crypto.randomUUID(), account_id: acc.id, currency: "SDG", amount, tax_amount: 1346.33, reference: "REF-SECRET", description: "سر الفاتورة", payee: { type: "supplier", supplier_id: w.agent, branch_id: w.branch } });
  await rpc(w, "import_expense_post", { p_expense: body(7919.57) });
  const [bill] = await bills(w);
  await page.goto(`/${w.id}/purchases/expenses/${bill.id}`);
  await expect(page.getByTestId("bill-total")).toContainText("9,265.9", { timeout: 20_000 }); // the owner does
  const { keeper, email } = await storekeeper(page, browser, w);
  const planted = ["7919.57", "7,919.57", "9265.9", "9,265.9", "1,346.33", bill.number, "REF-SECRET", "سر الفاتورة"], met: string[] = [], answers: Promise<{ url: string; text: string }>[] = [];
  keeper.on("response", (r) => { if (r.ok() && /text|json|x-component/.test(r.headers()["content-type"] ?? "") && !/_next\/static/.test(r.url())) answers.push(readBody(r, keeper.context(), { strict: true })); });
  for (const path of ["", "/purchases", `/purchases/expenses/${bill.id}`, "/purchases/unallocated", "/inventory/receipts", "/expense", "/search?q=IEX"]) {
    await keeper.goto(`/${w.id}${path}`);
    await keeper.waitForLoadState("networkidle");
    await expect(keeper.getByRole("button", { name: "سجّل مصروفًا" }), path).toHaveCount(0);
  }
  const read = await Promise.all(answers);
  expect(read.length).toBeGreaterThan(5);
  for (const a of read) for (const p of planted) if (a.text.includes(p)) met.push(`${a.url}: ${p}`);
  expect(met).toEqual([]);
  const own = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  expect((await own.auth.signInWithPassword({ email, password: PASSWORD })).error).toBeNull();
  expect((await own.from("purchase_expenses").select("id")).data).toEqual([]);
  for (const [fn, args] of [["import_expense_post", { p_expense: body(5) }], ["import_expense_cancel", { p_expense_id: bill.id, p_reason: "x", p_request_id: crypto.randomUUID() }]] as const)
    expect((await own.rpc(fn, { p_company_id: w.id, ...args })).error?.message, fn).toBe("INSUFFICIENT_PERMISSION");
});

test("on a phone nothing of it scrolls sideways", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  test.setTimeout(240_000);
  const w = await world(page);
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto(invoicePage(w));
  const part = await openPart(page), dialog = windowOf(page);
  await kind(w, part, "5123");
  await onAgent(page, part, "300", "51");
  expect(await dialog.evaluate((d) => d.scrollWidth - d.clientWidth)).toBeLessThanOrEqual(0);
  await part.getByRole("button", { name: "سجّل المصروف وأضفه للتوزيع" }).click();
  await expect(dialog.getByTestId("source-5123")).toBeVisible({ timeout: 20_000 });
  expect(await dialog.evaluate((d) => d.scrollWidth - d.clientWidth)).toBeLessThanOrEqual(0);
  const [bill] = await bills(w);
  for (const path of [`/purchases/expenses/${bill.id}`, "/purchases/unallocated", `/purchases/payments/new?supplier=${w.agent}`]) {
    await page.goto(`/${w.id}${path}`);
    await expect(page.locator("#main h1").first()).toBeVisible({ timeout: 20_000 });
    expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), path).toBeLessThanOrEqual(0);
  }
});
