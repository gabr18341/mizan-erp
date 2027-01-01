import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, BrowserContext, Page } from "@playwright/test";
import { hydrated } from "./hydration";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// Every list of documents follows the branch chosen in the shell (R42), against the real PostgREST (CI: local stack, E2E_REQUIRE_SUPABASE=1;
// elsewhere it names why it skips): the unit tests hold the address each list asks, only this holds that the address is understood. One owner,
// two branches, records of one, of both and of none, all made by the app's own functions. Each list: with the branch, the other's record is
// absent; without it, present.
const PASSWORD = "E2e-pass-" + Date.now();
const [LOCAL, DOMAIN] = (process.env.E2E_EMAIL ?? "e2e@mizan.test").split("@");
const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => { if (r.error) throw new Error(`${what}: ${r.error.message}`); return r.data; };
type Id = { id: string };

/** The records, by the branch they are of. */
async function records(db: SupabaseClient, companyId: string) {
  const rpc = async (fn: string, args: object, what = fn) => must(await db.rpc(fn, { p_company_id: companyId, ...args }), what) as Id & { number?: string };
  const code = String(Date.now()).slice(-7);
  const kh = await rpc("branch_upsert", { p_branch: { code: "KH", name_ar: "فرع الخرطوم" } });
  const whs = must(await db.from("warehouses").select("id,code,branch_id").eq("company_id", companyId).eq("kind", "normal"), "warehouses") as (Id & { code: string; branch_id: string })[];
  const whK = whs.find((w) => w.branch_id === kh.id)!, whM = whs.find((w) => w.branch_id !== kh.id)!;
  const main = whM.branch_id;
  const back = await rpc("warehouse_upsert", { p_warehouse: { branch_id: main, code: "BACK", name_ar: "مخزن الخلف" } });
  const boxes = must(await db.from("cash_accounts").select("id,branch_id").eq("company_id", companyId).eq("kind", "cash").eq("currency", "SDG"), "boxes") as (Id & { branch_id: string })[];
  const boxK = boxes.find((b) => b.branch_id === kh.id)!.id, boxM = boxes.find((b) => b.branch_id === main)!.id;
  const unit = must(await db.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as Id;
  const list = must(await db.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as Id;
  const item = async (n: string) => (await rpc("item_upsert", { p_item: { code: `${n}${code}`, name_ar: `أرز النيل ${n}`, kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }] } })).id;
  const rice = await item("A");
  await item("B");
  const itemUnit = must(await db.from("item_units").select("id").eq("item_id", rice).single(), "item unit") as Id;

  // opening stock: one document of each branch, one of both
  const opening = async (...rows: [string, string][]) => rpc("opening_stock_apply", { p_rows: rows.map(([w, n]) => ({ warehouse_code: w, item_code: `${n}${code}`, unit: "حبة", qty: "50", unit_cost: "3000" })) });
  await opening([whM.code, "A"]);
  await opening([whK.code, "A"]);
  await opening([whM.code, "B"], [whK.code, "B"]);
  const openings = must(await db.from("stock_openings").select("id,branch_ids").eq("company_id", companyId), "openings") as (Id & { branch_ids: string[] })[];
  const openingOf = (...b: string[]) => openings.find((o) => o.branch_ids.length === b.length && b.every((x) => o.branch_ids.includes(x)))!.id;

  const customer = (name: string, branch_ids?: string[]) => rpc("customer_upsert", { p_customer: { name, currency: "SDG", ...(branch_ids ? { all_branches: false, branch_ids } : {}) } });
  await customer("عميل الرئيسي", [main]);
  await customer("عميل الخرطوم", [kh.id]);
  await customer("عميل الجميع");

  const transfer = async (from: string, to: string) => (await rpc("stock_transfer_save_draft", { p_transfer: { source_warehouse_id: from, dest_warehouse_id: to, lines: [{ item_id: rice, unit_id: unit.id, qty: 1 }] } })).id;
  const transfers = { inside: await transfer(whM.id, back.id), out: await transfer(whM.id, whK.id), into: await transfer(whK.id, whM.id) };

  const cost = must(await db.from("accounts").select("id").eq("company_id", companyId).eq("code", "5221").single(), "expense account") as Id;
  const voucher = async (v: object) => { const d = await rpc("voucher_save_draft", { p_voucher: v }); return (await rpc("voucher_post", { p_voucher_id: d.id })).number ?? ""; };
  const vouchers = {
    between: await voucher({ type: "transfer", cash_account_id: boxM, to_cash_account_id: boxK, amount: 700 }),
    main: await voucher({ type: "expense", cash_account_id: boxM, category_account_id: cost.id, amount: 100 }),
    kh: await voucher({ type: "expense", cash_account_id: boxK, category_account_id: cost.id, amount: 200 }),
  };

  const sale = async (warehouse_id: string) => {
    const d = await rpc("sales_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id, lines: [{ item_id: rice, item_unit_id: itemUnit.id, qty: 1, unit_price: 5000 }], payments: [{ method: "cash", amount: 5000, currency: "SDG" }] } });
    await rpc("sales_invoice_post", { p_invoice_id: d.id });
    return must(await db.from("sales_invoices").select("id,number").eq("id", d.id).single(), "sale") as Id & { number: string };
  };
  const sales = { main: await sale(whM.id), kh: await sale(whK.id) };

  const buy = async (name: string, warehouse_id: string) => {
    const s = await rpc("supplier_upsert", { p_supplier: { name } });
    const d = await rpc("purchase_invoice_save_draft", { p_invoice: { request_id: crypto.randomUUID(), warehouse_id, supplier_id: s.id, supplier_invoice_no: `S${code}`, lines: [{ item_id: rice, unit_id: unit.id, qty: 2, unit_cost: 3000 }] } });
    await rpc("purchase_invoice_post", { p_invoice_id: d.id, p_request_id: crypto.randomUUID() });
    const [i, p] = [must(await db.from("purchase_invoices").select("number").eq("id", d.id).single(), "purchase"), must(await db.from("suppliers").select("code").eq("id", s.id).single(), "supplier")] as [{ number: string }, { code: string }];
    return { number: i.number, supplier: p.code };
  };
  const purchases = { main: await buy("مورد الرئيسي", whM.id), kh: await buy("مورد الخرطوم", whK.id) };

  const employee = async (full_name: string, branch_id: string) => {
    const e = await rpc("employee_upsert", { p_employee: { full_name, branch_id, hired_on: "2025-01-01" } });
    await rpc("employee_salary_set", { p_employee_id: e.id, p_salary: { effective_from: "2025-01-01", basic: 200000 } });
    return e.id;
  };
  const [stays, moves] = [await employee("خالد الرئيسي", main), await employee("سلمى المنقولة", kh.id)];
  // the company's month, not UTC's: from 22:00 UTC of a month's last day the company is in the next one
  const month = new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format(new Date()).slice(0, 7);
  const before = (n: number) => { const d = new Date(`${month}-01T00:00:00Z`); d.setUTCMonth(d.getUTCMonth() - n); return d.toISOString().slice(0, 10); };
  const run = async (p_month: string, p_branch_id?: string) => {
    const r = await rpc("payroll_run_create", { p_month, ...(p_branch_id ? { p_branch_id } : {}) });
    return (must(await db.from("payroll_runs").select("number").eq("id", r.id).single(), "run") as { number: string }).number;
  };
  const runs = { all: await run(before(0)), main: await run(before(1), main), kh: await run(before(2), kh.id) };
  const advance = async (employee_id: string, cash_account_id: string) => {
    const a = await rpc("advance_create", { p_advance: { request_id: crypto.randomUUID(), employee_id, amount: 1000, installments: 1, start_month: month, cash_account_id } });
    return (must(await db.from("employee_advances").select("number").eq("id", a.id).single(), "advance") as { number: string }).number;
  };
  const advances = { main: await advance(stays, boxM), kh: await advance(moves, boxK) };
  await rpc("employee_upsert", { p_employee: { id: moves, branch_id: main } }, "the employee moves");

  return { companyId, main, kh: kh.id, itemCode: `A${code}`, openings: { main: openingOf(main), kh: openingOf(kh.id), both: openingOf(main, kh.id) }, transfers, vouchers, sales, purchases, runs, advances };
}

let skipReason: string | null = "BLOCKER: Supabase was not probed";
let w: Awaited<ReturnType<typeof records>>;
let db: SupabaseClient;
let state: Awaited<ReturnType<BrowserContext["storageState"]>>;

/** One owner and one company for the whole file; a failed test starts the next one with another. */
async function owner(browser: Browser) {
  const email = `${LOCAL}+e2e-lists${Date.now()}@${DOMAIN}`;
  const context = await browser.newContext({ baseURL: test.info().project.use.baseURL });
  const page = await context.newPage();
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("بقالة الفرعين");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  w = await records(db, page.url().split("/").pop()!);
  state = await context.storageState();
  await context.close();
}

test.beforeAll(async ({ browser }) => {
  test.setTimeout(180_000);
  skipReason = dbSkipReason(await probeSupabase());
  if (skipReason === null) await owner(browser);
});

test.describe("the lists follow the shell's branch (database)", () => {
  test.use({ storageState: async ({}, give) => { await give(state); } });
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  /** The page shown: after a move Next may keep the previous one alive and hidden. */
  const row = (page: Page, text: string) => page.getByRole("main").getByRole("row").filter({ hasText: text }).filter({ visible: true });
  const note = (page: Page) => page.getByTestId("branch-note").filter({ visible: true });
  /** `path` for the Khartoum branch: `has` are there and `not` are not; for every branch: all of them. */
  async function follows(page: Page, path: string, has: string[], not: string[], find: (page: Page, x: string) => ReturnType<typeof row> = row) {
    const url = `/${w.companyId}/${path}`;
    await page.goto(`${url}${path.includes("?") ? "&" : "?"}branch=${w.kh}`);
    await expect(note(page)).toContainText("فرع الخرطوم");
    for (const x of has) await expect(find(page, x), `${x} in Khartoum`).toHaveCount(1);
    for (const x of not) await expect(find(page, x), `${x} not in Khartoum`).toHaveCount(0);
    await page.goto(url);
    for (const x of [...has, ...not]) await expect(find(page, x), `${x} in all`).toHaveCount(1);
    await expect(note(page)).toHaveCount(0);
  }
  const linkTo = (page: Page, id: string) => page.getByRole("main").locator(`a[href*="${id}"]`).filter({ visible: true });

  test("customers: open to the branch or to all; a search; the Excel file", async ({ page }) => {
    await follows(page, "sales/customers", ["عميل الخرطوم", "عميل الجميع"], ["عميل الرئيسي"]);
    await follows(page, `sales/customers?q=${encodeURIComponent("عميل")}`, ["عميل الخرطوم", "عميل الجميع"], ["عميل الرئيسي"]);
    // his search finds nobody here: said of this branch, and found in all with one press
    await page.goto(`/${w.companyId}/sales/customers?q=${encodeURIComponent("الرئيسي")}&branch=${w.kh}`);
    await expect(page.getByTestId("branch-empty")).toContainText("فرع الخرطوم");
    await page.getByRole("link", { name: "ابحث في كل الفروع" }).click();
    await expect(row(page, "عميل الرئيسي")).toHaveCount(1);
    const file = async (branch: string) => {
      await page.goto(`/${w.companyId}/sales/customers${branch}`);
      const href = await page.locator('a[href^="/api/sales/export/customers"]').filter({ visible: true }).getAttribute("href");
      const res = await page.request.get(href!);
      expect(res.status()).toBe(200);
      return res.text();
    };
    const one = await file(`?branch=${w.kh}`), all = await file("");
    for (const name of ["عميل الخرطوم", "عميل الجميع"]) expect(one).toContain(name);
    expect(one).not.toContain("عميل الرئيسي");
    expect(all).toContain("عميل الرئيسي");
  });

  test("vouchers: a transfer between boxes of two branches shows in each, once", async ({ page }) => {
    await follows(page, "accounting/vouchers", [w.vouchers.between, w.vouchers.kh], [w.vouchers.main]);
    await page.goto(`/${w.companyId}/accounting/vouchers?branch=${w.main}`);
    await expect(row(page, w.vouchers.between)).toHaveCount(1);
    await expect(row(page, w.vouchers.kh)).toHaveCount(0);
  });

  test("opening stock: a document of both branches shows in each", async ({ page }) => {
    await follows(page, "inventory/opening", [w.openings.kh, w.openings.both], [w.openings.main], linkTo);
  });

  test("transfers, tab «all»: from the branch or to it", async ({ page }) => {
    await follows(page, "inventory/transfers?tab=all", [w.transfers.out, w.transfers.into], [w.transfers.inside], linkTo);
  });

  test("payroll: a run of every branch always shows, and says so", async ({ page }) => {
    await follows(page, "hr/payroll", [w.runs.all, w.runs.kh], [w.runs.main]);
    await page.goto(`/${w.companyId}/hr/payroll?branch=${w.kh}`);
    await expect(row(page, w.runs.all)).toContainText("كل الفروع");
  });

  test("advances: of the branch that paid; the employee who moved since keeps his name", async ({ page }) => {
    await follows(page, "hr/advances", [w.advances.kh], [w.advances.main]);
    await page.goto(`/${w.companyId}/hr/advances?branch=${w.kh}`);
    await expect(row(page, w.advances.kh)).toContainText("سلمى المنقولة");
  });

  test("purchase invoices and what we owe", async ({ page }) => {
    await follows(page, "purchases/invoices", [w.purchases.kh.number], [w.purchases.main.number]);
    await follows(page, "purchases/payables", [w.purchases.kh.supplier], [w.purchases.main.supplier], (p, code) => p.getByTestId(`payable-${code}`).filter({ visible: true }));
  });

  test("journals: of the branch, and an entry of another branch with a line on it", async ({ page }) => {
    const rows = page.getByRole("main").getByRole("row").filter({ visible: true });
    const expenses = rows.filter({ hasText: "مصروف" }), between = rows.filter({ hasText: "تحويل بين الصناديق" });
    await page.goto(`/${w.companyId}/accounting/journals`);
    await expect(rows.nth(1)).toBeVisible();
    await expect(note(page)).toHaveCount(0);
    await expect(expenses).toHaveCount(2);
    await expect(between).toHaveCount(1);
    for (const [branch, name, code] of [[w.kh, "فرع الخرطوم", "JV-KH-"], [w.main, "الفرع الرئيسي", "JV-MAIN-"]]) {
      await page.goto(`/${w.companyId}/accounting/journals?branch=${branch}`);
      await expect(note(page)).toContainText(name);
      await expect(expenses).toHaveCount(1);
      await expect(expenses).toContainText(code);
      // the transfer's entry is the main branch's, with a line on each
      await expect(between).toHaveCount(1);
      await expect(between).toContainText("JV-MAIN-");
    }
  });

  test("sales invoices: the switcher changes the open list; the other branch's invoice opens by its link, and back is the list as it was", async ({ page }) => {
    await follows(page, "sales/invoices", [w.sales.kh.number], [w.sales.main.number]);
    const sw = page.locator("#branch-switcher");
    await hydrated(sw);
    await sw.selectOption(w.kh);
    await expect(row(page, w.sales.main.number)).toHaveCount(0);
    await expect(row(page, w.sales.kh.number)).toHaveCount(1);
    await sw.selectOption(w.main);
    await expect(row(page, w.sales.kh.number)).toHaveCount(0);
    await expect(row(page, w.sales.main.number)).toHaveCount(1);
    await expect(note(page)).toContainText("الفرع الرئيسي");
    await page.goto(`/${w.companyId}/sales/invoices/${w.sales.kh.id}?branch=${w.main}`);
    await expect(page.getByTestId("invoice-total").filter({ visible: true })).toContainText("5,000");
    await page.goBack();
    await expect(row(page, w.sales.main.number)).toHaveCount(1);
    await expect(row(page, w.sales.kh.number)).toHaveCount(0);
    await expect(sw).toHaveValue(w.main);
  });

  test("a sale of the other branch whose answer was lost: «open the list» opens the one that holds it", async ({ page }) => {
    test.setTimeout(90_000);
    await page.goto(`/${w.companyId}/sales/new?branch=${w.main}`);
    const store = selectField(page, "المخزن");
    await hydrated(store);
    await pickOption(store, "فرع الخرطوم");
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill(w.itemCode);
    await picker.press("Enter");
    await expect(page.getByTestId("sale-total")).toContainText("5,000");
    // the press reaches the server and is recorded there; its answer never arrives
    let lost = 0;
    await page.route("**/sales/new**", async (route) => {
      if (route.request().method() !== "POST") return route.fallback();
      await route.fetch();
      lost++;
      await route.abort("connectionreset");
    });
    const press = page.getByRole("button", { name: "اعتمد البيع" });
    await press.click();
    await expect.poll(() => lost, { timeout: 20_000 }).toBe(1);
    await page.unroute("**/sales/new**");
    await expect(press).toBeEnabled({ timeout: 20_000 });
    const made = must(await db.from("sales_invoices").select("number").eq("company_id", w.companyId).eq("branch_id", w.kh).eq("status", "posted").neq("id", w.sales.kh.id).single(), "the lost sale") as { number: string };
    // changed, and pressed again: nothing is recorded, he is told to look in the list first
    await page.getByLabel(/^الكمية أرز النيل/).fill("2");
    await press.click();
    const open = page.getByRole("link", { name: "افتح قائمة الفواتير" });
    await expect(open).toBeVisible({ timeout: 20_000 });
    await expect(open).toHaveAttribute("href", `/${w.companyId}/sales/invoices`);
    await page.goto(`/${w.companyId}/sales/invoices?branch=${w.main}`); // the list of the shell's branch would have hidden it
    await expect(row(page, w.sales.main.number)).toHaveCount(1);
    await expect(row(page, made.number)).toHaveCount(0);
    await page.goto(`/${w.companyId}/sales/invoices`);
    await expect(row(page, made.number)).toHaveCount(1);
  });
});
