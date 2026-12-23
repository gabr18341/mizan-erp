import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// Printing inside the app against a real database (CI: local stack; not run where there is none). For each document: the paper of
// /[companyId]/print (document_view under the member's session) holds every word of its share link, plus the company's logo; pressing «اطبع»
// leaves no live link behind and changes no status; another company's owner gets nothing; a member of one branch reads the whole of his own
// branch's documents (what is still owed when a deposit covers it, the payslip of an employee who moved since).
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
// a 1 x 1 PNG
const PNG = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==", "base64");

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};
type Id = { id: string };

async function company(page: Page): Promise<{ companyId: string; db: SupabaseClient }> {
  const [local, domain] = E2E_EMAIL.split("@");
  const email = `${local}+e2e-inprint${stamp()}@${domain}`;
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
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  if ((await db.auth.signInWithPassword({ email, password: PASSWORD })).error) throw new Error("fixture sign-in");
  return { companyId: page.url().split("/").pop()!, db };
}

/** One document of each kind, through the RPCs, in a company with its legal data and a logo. */
async function documents({ companyId, db }: { companyId: string; db: SupabaseClient }) {
  const rpc = async (name: string, args: object) => must(await db.rpc(name, { p_company_id: companyId, ...args }), name) as Id & Record<string, unknown>;
  const one = async (table: string, cols: string, where: Record<string, unknown>) => must(await db.from(table).select(cols).eq("company_id", companyId).match(where).limit(1).single(), table) as unknown as Id & Record<string, string>;
  await rpc("company_profile_update", { p_profile: { legal_name: "شركة النيل للتجارة", name_en: "Nile Trading", tax_number: "300123", commercial_registration: "CR-9", address: "شارع 1", city: "الخرطوم", phone: "+249912000111" } });
  const path = `${companyId}/logo/${crypto.randomUUID()}.png`;
  const up = await db.storage.from("company-logos").upload(path, PNG, { contentType: "image/png" });
  if (up.error) throw new Error(`logo: ${up.error.message}`);
  await rpc("company_update_settings", { p_settings: { logo_path: path } });

  const wh = await one("warehouses", "id,branch_id,code", { kind: "normal" });
  const unit = await one("units", "id", { name_ar: "حبة" });
  const list = await one("price_lists", "id", { is_default: true });
  const box = await one("cash_accounts", "id", { currency: "SDG", kind: "cash" });
  const code = `INP${stamp().slice(-6)}`;
  const item = await rpc("item_upsert", { p_item: { code, name_ar: "أرز النيل 1 كيلو", name_en: "Nile rice 1 kg", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }] } });
  await rpc("opening_stock_apply", { p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "100", unit_cost: "3000" }] });
  const iu = await one("item_units", "id", { item_id: item.id });
  const customer = await rpc("customer_upsert", { p_customer: { name: "مؤسسة الأمل", currency: "SDG", phone: "0912345678", address: "الخرطوم بحري، شارع المعونة", payment_terms_days: 30, tax_number: "310998", commercial_registration: "CR-B" } });
  await rpc("customer_opening_set", { p_opening: { request_id: crypto.randomUUID(), customer_id: customer.id, lines: [{ amount: 1200, due_date: null, reference: "Q-17" }] } });

  const line = (qty: number) => ({ item_id: item.id, item_unit_id: iu.id, qty, unit_price: 5000 });
  const invoice = await rpc("sales_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id: wh.id, customer_id: customer.id, discount: 500.5, notes: "التسليم صباحاً", lines: [line(3), line(2)],
    payments: [{ method: "cash", amount: 4000, currency: "SDG" }, { method: "credit", amount: 20499.5, currency: "SDG" }] } });
  await rpc("sales_invoice_post", { p_invoice_id: invoice.id });
  const debit = (must(await db.rpc("report_ar_aging", { p_company_id: companyId, p_filters: { customer_id: customer.id } }), "aging") as { rows: { items: { kind: string; debit_id: string | null }[] }[] })
    .rows[0].items.find((x) => x.kind === "debit")!.debit_id;
  const receipt = await rpc("customer_receipt_post", { p_receipt: { request_id: crypto.randomUUID(), customer_id: customer.id, cash_account_id: box.id, amount: 3000, reference: "TRX-3",
    allocations: [{ invoice_id: invoice.id, amount: 1500 }, { debit_id: debit, amount: 700 }] } });
  const sold = must(await db.from("sales_invoice_lines").select("id").eq("company_id", companyId).eq("invoice_id", invoice.id).order("line_no").limit(1).single(), "sold line") as Id;
  const returned = async (amount: number) => db.rpc("sales_return_post", { p_company_id: companyId, p_return: { request_id: crypto.randomUUID(), invoice_id: invoice.id, notes: "كيس تالف", lines: [{ original_line_id: sold.id, qty: 1 }],
    payments: [{ method: "credit", amount, currency: "SDG" }] } });
  // the refund is the line less its share of the discount: the server says it when the amount is another
  let back = await returned(5000);
  if (back.error) {
    const total = (JSON.parse(back.error.details ?? "{}") as { errors?: { total?: number }[] }).errors?.[0]?.total;
    if (typeof total !== "number") throw new Error(`sales_return_post: ${back.error.message} ${back.error.details}`);
    back = await returned(total);
  }
  const ret = must(back, "sales_return_post") as Id;
  const quote = await rpc("sales_quote_save", { p_quote: { branch_id: wh.branch_id, customer_id: customer.id, valid_until: "2099-12-31", notes: "شامل التوصيل", lines: [line(2)] } });
  const supplier = await rpc("supplier_upsert", { p_supplier: { name: "مطاحن سيقا", phone: "0912333444" } });
  const order = await rpc("purchase_order_save", { p_order: { request_id: crypto.randomUUID(), warehouse_id: wh.id, supplier_id: supplier.id, status: "sent", notes: "على دفعتين", lines: [{ item_id: item.id, unit_id: unit.id, qty: 40, unit_cost: 18500 }] } });
  const employee = await rpc("employee_upsert", { p_employee: { full_name: "خالد عثمان", phone: "0912777888", branch_id: wh.branch_id, hired_on: "2025-01-01" } });
  await rpc("employee_salary_set", { p_employee_id: employee.id, p_salary: { effective_from: "2025-01-01", basic: 240000 } });
  const month = new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format(new Date()).slice(0, 7);
  const run = (await rpc("payroll_run_create", { p_month: `${month}-01` })) as unknown as { id: string; lines: Id[] };
  await rpc("payroll_run_approve", { p_run_id: run.id });
  const papers: Record<string, string> = { sales_invoice: invoice.id, customer_receipt: receipt.id, sales_return: ret.id, sales_quote: quote.id, purchase_order: order.id, payslip: run.lines[0].id };

  // the same types again, in the states that draw another paper: [what, type, id]
  const more: [string, string, string][] = [];
  const sell = async (what: string, customerId: string, payments: object[], price = 5000) => {
    const i = await rpc("sales_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id: wh.id, customer_id: customerId, lines: [{ ...line(1), unit_price: price }], payments } });
    await rpc("sales_invoice_post", { p_invoice_id: i.id });
    more.push([what, "sales_invoice", i.id]);
    return i.id;
  };
  const cancelled = await sell("cancelled", customer.id, [{ method: "credit", amount: 5000, currency: "SDG" }]);
  await rpc("sales_invoice_cancel", { p_invoice_id: cancelled, p_reason: "سُجّلت مرتين" });
  // a deposit of 8,000 first, then 5,000 on credit: the invoice still owes its 5,000
  const depositor = await rpc("customer_upsert", { p_customer: { name: "صاحب العربون", currency: "SDG", phone: "0912345679", payment_terms_days: 30 } });
  const deposit = await rpc("customer_receipt_post", { p_receipt: { request_id: crypto.randomUUID(), customer_id: depositor.id, cash_account_id: box.id, amount: 8000, allocations: [] } });
  more.push(["deposit", "customer_receipt", deposit.id]);
  const depositInvoice = await sell("after a deposit", depositor.id, [{ method: "credit", amount: 5000, currency: "SDG" }]);
  await rpc("exchange_rate_set", { p_currency: "USD", p_rate: 2500 });
  const dollars = await rpc("customer_upsert", { p_customer: { name: "عميل الدولار", currency: "USD", phone: "0912345670", payment_terms_days: 30 } });
  await sell("dollars", dollars.id, [{ method: "credit", amount: 2.5, currency: "USD" }], 2.5);
  more.push(["dollar quote", "sales_quote", (await rpc("sales_quote_save", { p_quote: { branch_id: wh.branch_id, customer_id: dollars.id, valid_until: "2099-12-31", lines: [{ ...line(2), unit_price: 2.5 }] } })).id]);

  // a sale of the till to the walk-in customer, uploaded as the device does (pos_sync)
  const terminal = await rpc("terminal_register", { p_branch_id: wh.branch_id, p_name: "الكاشير 1", p_fingerprint: `fp-${stamp()}` });
  await rpc("terminal_approve", { p_terminal_id: terminal.id });
  const till = await one("pos_terminals", "id,code", { id: terminal.id });
  const me = await one("company_members", "id", { role: "owner" });
  const shift = crypto.randomUUID(), number = `${till.code}-000001`;
  const synced = (await rpc("pos_sync", { p_terminal_id: terminal.id, p_batch: { docs: [
    { seq: 1, kind: "shift", payload: { client_uuid: shift, cashier_member_id: me.id, opened_at: new Date(Date.now() - 60_000).toISOString(), opening_cash: "0" } },
    { seq: 2, kind: "invoice", payload: { client_uuid: crypto.randomUUID(), number, shift_client_uuid: shift, cashier_member_id: me.id, client_created_at: new Date().toISOString(), customer_id: null, currency: "SDG",
      lines: [{ item_id: item.id, item_unit_id: iu.id, qty: "1", unit_price: "5000", discount: "0", tax_id: null, tax_amount: "0", line_total: "5000", weight_from_barcode: false }],
      discount: "0", totals: { subtotal: "5000", discount_total: "0", tax_total: "0", total: "5000" }, payments: [{ method: "cash", amount: "5000", currency: "SDG" }], change_due: "0", type: "invoice" } },
  ] } })) as unknown as { results: { status: string; error_code?: string }[] };
  if (synced.results.some((r) => r.status !== "posted")) throw new Error(`pos_sync: ${JSON.stringify(synced.results)}`);
  more.push(["till", "sales_invoice", (await one("sales_invoices", "id", { number })).id]);

  // the employee moves to another branch after his payslip
  const far = await rpc("branch_upsert", { p_branch: { code: "KH", name_ar: "فرع الخرطوم" } });
  await rpc("employee_upsert", { p_employee: { id: employee.id, branch_id: far.id } });
  return { quoteId: quote.id, runId: run.id, papers, more, depositInvoice };
}

/** A member of the main branch alone, signed in in a browser of his own (an invitation, as statement-share.spec.ts). */
async function memberOf(owner: Page, browser: Browser, companyId: string, role: string): Promise<Page> {
  const [local, domain] = E2E_EMAIL.split("@");
  const email = `${local}+e2e-inprint-${role.replace("_", "-")}${stamp()}@${domain}`;
  await owner.goto(`/${companyId}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption(role);
  await owner.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await owner.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await owner.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const page = await (await browser.newContext()).newPage();
  await page.goto(link);
  await page.getByRole("link", { name: "أنشئ حساباً" }).click();
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.getByRole("button", { name: "اقبل الدعوة" }).click();
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return page;
}

const sheet = (page: Page) => page.locator("article.mz-pd").filter({ visible: true });
const words = async (page: Page) => (await sheet(page).innerText()).replace(/\s+/g, " ").trim();

test.describe("printing inside the app", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("each document: every word of its share link, the company's logo, no link left behind, nothing for a stranger", async ({ page, browser }) => {
    test.setTimeout(480_000);
    const w = await company(page);
    const d = await documents(w);
    const live = async (type: string, id: string) => (must(await w.db.rpc("share_link_revoke", { p_company_id: w.companyId, p_doc_type: type, p_doc_id: id }), "revoke") as { revoked: number }).revoked;

    // «اطبع» on the documents' own screens: the page inside the app opens, and there is no link to revoke after it
    const screens: [string, string, string | RegExp][] = [["sales_invoice", `sales/invoices/${d.papers.sales_invoice}`, "اطبع A4"], ["sales_return", `sales/returns/${d.papers.sales_return}`, "اطبع A4"],
      ["customer_receipt", `sales/receipts/${d.papers.customer_receipt}`, "اطبع A4"], ["sales_quote", `sales/quotes/${d.papers.sales_quote}`, "اطبع A4"],
      ["purchase_order", `purchases/orders/${d.papers.purchase_order}`, "صفحة المورد للطباعة"], ["payslip", `hr/payroll/${d.runId}`, ""]];
    for (const [type, screen, label] of screens) {
      await page.goto(`/${w.companyId}/${screen}`);
      const button = type === "payslip" ? page.getByTestId(`slip-print-${d.papers.payslip}`) : page.getByRole("button", { name: label });
      await expect(button).toBeEnabled();
      const popup = page.waitForEvent("popup");
      await button.click();
      const paper = await popup;
      await paper.waitForURL(new RegExp(`/${w.companyId}/print/${type}/${d.papers[type]}`), { timeout: 20_000 });
      await expect(sheet(paper)).toBeVisible({ timeout: 20_000 });
      await paper.close();
      expect(await live(type, d.papers[type]), `${type}: live links after a print`).toBe(0);
    }
    expect((must(await w.db.from("sales_quotes").select("status").eq("id", d.quoteId).single(), "quote") as { status: string }).status).toBe("draft");

    const guest = await (await browser.newContext()).newPage();
    const linkPaper = new Map<string, string>(); // the words of each link's page, in the page's language
    for (const [what, type, id] of [...Object.entries(d.papers).map(([t, i]) => [t, t, i]), ...d.more]) {
      const token = must(await w.db.rpc("share_link_create", { p_company_id: w.companyId, p_doc_type: type, p_doc_id: id }), `share ${what}`) as unknown as string;
      for (const lang of ["", "?lang=both"]) {
        await guest.goto(`/share/${token}${lang}`);
        await page.goto(`/${w.companyId}/print/${type}/${id}${lang}`);
        await expect(sheet(guest)).toBeVisible();
        await expect(sheet(page)).toBeVisible();
        expect(await words(page), `${what}${lang}`).toBe(await words(guest));
        if (!lang) linkPaper.set(id, await words(guest));
        await expect(guest.locator(".mz-pd__logo")).toHaveCount(0);
        const logo = sheet(page).locator(".mz-pd__logo");
        await expect.poll(() => logo.evaluate((i) => (i as HTMLImageElement).naturalWidth), `${what}: the logo is drawn`).toBeGreaterThan(0);
      }
    }

    const paperOf = (id: string) => linkPaper.get(id)!;
    expect(paperOf(d.papers.sales_invoice)).toContain("الخرطوم بحري، شارع المعونة");
    expect(paperOf(d.papers.sales_quote)).toContain("0912345678");
    expect(paperOf(d.papers.sales_return)).not.toContain("0912345678"); // only on an invoice and a quote
    expect(paperOf(d.depositInvoice)).toMatch(/المتبقي على العميل:? 5,000/);

    // members of the main branch alone read the same papers as the links: nothing is «—» for them
    const same = async (member: Page, type: string, id: string) => {
      await member.goto(`/${w.companyId}/print/${type}/${id}`);
      await expect(sheet(member)).toBeVisible({ timeout: 20_000 });
      expect(await words(member), type).toBe(paperOf(id));
    };
    const manager = await memberOf(page, browser, w.companyId, "branch_manager");
    for (const [type, id] of [["sales_invoice", d.depositInvoice], ["sales_invoice", d.papers.sales_invoice], ["customer_receipt", d.papers.customer_receipt], ["sales_return", d.papers.sales_return], ["sales_quote", d.papers.sales_quote]]) await same(manager, type, id);
    await manager.goto(`/${w.companyId}/print/payslip/${d.papers.payslip}`); // not his to see
    await expect(manager.getByText("خالد عثمان")).toHaveCount(0);
    await expect(manager.locator("article.mz-pd")).toHaveCount(0);
    const hr = await memberOf(page, browser, w.companyId, "hr");
    await same(hr, "payslip", d.papers.payslip);

    // another company's owner, signed in: no document of this one
    const other = await (await browser.newContext()).newPage();
    const theirs = await company(other);
    for (const [type, id] of Object.entries(d.papers)) {
      for (const c of [w.companyId, theirs.companyId]) {
        await other.goto(`/${c}/print/${type}/${id}`);
        await expect(other.locator("article.mz-pd")).toHaveCount(0);
        await expect(other.getByText("مؤسسة الأمل").or(other.getByText("خالد عثمان")).or(other.getByText("مطاحن سيقا"))).toHaveCount(0);
      }
    }
  });
});
