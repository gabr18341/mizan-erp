import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { expectNotice, notices } from "./notice";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// Sales against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips), T004 Task 9:
// the owner's phone shows the three numbers first; a credit invoice lands in «الديون» and its WhatsApp reminder carries the customer's statement link;
// that link opened without a session shows the statement and nothing else; a double click on «اعتمد البيع» makes one invoice.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

type World = { companyId: string; owner: SupabaseClient; itemCode: string; customer: { id: string; code: string; name: string } };

/** An owner with a company, an item sold at 5,000 with 100 in stock, and a credit customer with a Sudanese phone. */
async function world(page: Page): Promise<World> {
  const email = testEmail("sales-owner");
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
  const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await owner.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  const wh = must(await owner.from("warehouses").select("code").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { code: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  const itemCode = `RIC${stamp().slice(-6)}`;
  must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code: itemCode, name_ar: "أرز النيل 1 كيلو", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
  } }), "item_upsert");
  must(await owner.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [{ warehouse_code: wh.code, item_code: itemCode, unit: "حبة", qty: "100", unit_cost: "3000" }] }), "opening");
  const upserted = must(await owner.rpc("customer_upsert", { p_company_id: companyId, p_customer: {
    name: "محمد أحمد", phone: "0912345678", currency: "SDG", credit_limit: 1000000, payment_terms_days: 30,
  } }), "customer_upsert") as { id: string };
  const customer = must(await owner.from("customers").select("id,code,name").eq("id", upserted.id).single(), "customer") as { id: string; code: string; name: string };
  return { companyId, owner, itemCode, customer };
}

/** Fills a sale of 2 of the item to the customer, all on credit, up to (not including) «اعتمد البيع». */
async function fillCreditSale(page: Page, w: World) {
  await page.goto(`/${w.companyId}/sales/new`);
  await pickOption(selectField(page, "العميل"), w.customer.code, w.customer.name);
  const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
  await expect(picker).toBeEnabled();
  await picker.fill(w.itemCode);
  await picker.press("Enter");
  const qty = page.getByLabel("الكمية أرز النيل 1 كيلو", { exact: true });
  await expect(qty).toHaveCount(1);
  await qty.fill("2");
  await expect(page.getByTestId("sale-total")).toContainText("10,000");
  await page.getByRole("combobox", { name: "طريقة الدفع" }).selectOption("credit");
  await expect(page.getByTestId("sale-remaining")).toHaveText("المدفوع يساوي الإجمالي");
}

test.describe("sales", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the owner's phone shows the three numbers first", async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    const w = await world(page);
    await page.goto(`/${w.companyId}`);
    const kpis = page.locator("output[data-testid^='kpi-']");
    await expect(kpis.first()).toBeVisible();
    const ids = await kpis.evaluateAll((els) => els.map((e) => e.getAttribute("data-testid")));
    expect(ids.slice(0, 3)).toEqual(["kpi-sales-today", "kpi-debts", "kpi-low-stock"]);
    for (const id of ids.slice(0, 3)) await expect(page.getByTestId(id!)).toBeInViewport();
    const width = await page.evaluate(() => document.documentElement.scrollWidth);
    expect(width).toBeLessThanOrEqual(390);
  });

  test("the dashboard's trends: the period's sales against the one before, and charts that open their report with the same filters", async ({ page }) => {
    const w = await world(page);
    await fillCreditSale(page, w);
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}/, { timeout: 20_000 });

    await page.goto(`/${w.companyId}`);
    // this month by default: 10,000 sold, nothing the month before → no honest percentage, so «no comparison» and no arrow
    await expect(page.getByTestId("dash-period-month")).toHaveAttribute("aria-current", "page");
    await expect(page.getByTestId("trend-sales")).toContainText("10,000");
    await expect(page.getByText("لا مقارنة").first()).toBeVisible();
    const chart = page.getByTestId("chart-sales");
    await expect(chart).toBeVisible();
    // the chart is drawn (Recharts, fetched after the page) and its figures are also a table for screen readers
    await expect(chart.locator(".recharts-surface")).toBeVisible({ timeout: 15_000 });
    await expect(chart.getByRole("table")).toContainText("10,000");
    // «التقرير التفصيلي» opens the sales report by day over the chart's days
    const detail = chart.getByRole("link", { name: "التقرير التفصيلي" });
    await expect(detail).toHaveAttribute("href", /\/sales\/reports\?group=day&from=\d{4}-\d{2}-01&to=\d{4}-\d{2}-\d{2}$/);
    await expect(page.getByTestId("chart-categories")).toBeVisible();
    await expect(page.getByTestId("chart-debts")).toContainText("10,000");

    // 7 days: the period is in the address, the chart shows the last 7 days and a click on today's point opens that day's report
    await page.getByTestId("dash-period-7d").click();
    await expect(page).toHaveURL(/\?period=7d$/);
    await expect(page.getByTestId("dash-period-7d")).toHaveAttribute("aria-current", "page");
    await expect(page.getByTestId("chart-sales").getByRole("table").locator("tbody tr")).toHaveCount(7);
    const surface = page.getByTestId("chart-sales").locator(".recharts-surface");
    await expect(surface).toBeVisible({ timeout: 15_000 });
    await surface.scrollIntoViewIfNeeded();
    const box = (await surface.boundingBox())!;
    // RTL: time runs from the right, so today (the last point) is at the left end of the plot
    await page.mouse.move(box.x + 60, box.y + box.height / 2);
    await page.mouse.move(box.x + 50, box.y + box.height / 2, { steps: 4 });
    await expect(page.locator(".mz-chart-tip")).toContainText("10,000");
    await page.mouse.click(box.x + 50, box.y + box.height / 2);
    await expect(page).toHaveURL(/\/sales\/reports\?group=day&from=(\d{4}-\d{2}-\d{2})&to=\1$/, { timeout: 15_000 });
    const width = await page.evaluate(() => document.documentElement.scrollWidth);
    expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
  });

  test("a posted sale says so with its invoice's link, and what it warned of names that invoice and outlives the next one (T014-2 fix 1)", async ({ page }) => {
    const w = await world(page);
    must(await w.owner.rpc("company_update_settings", { p_company_id: w.companyId, p_settings: { allow_negative_stock: true } }), "settings");
    // 150 of the 100 in stock, then 2 more: both leave the item below zero
    await fillCreditSale(page, w);
    await page.getByLabel("الكمية أرز النيل 1 كيلو", { exact: true }).fill("150");
    await expect(page.getByTestId("sale-total")).toContainText("750,000");
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    const done = await expectNotice(page, "success", "اعتُمدت الفاتورة.", { timeout: 20_000 });
    await expect(done.getByRole("link")).toHaveText(/^INV-MAIN-\d+$/);
    await expect(done.getByRole("link")).toHaveAttribute("href", /\/sales\/invoices\/[0-9a-f-]{36}/);
    const first = (await done.getByRole("link").innerText()).trim();
    const warned = notices(page, "warning").filter({ hasText: "صار رصيد بعض الأصناف سالباً" });
    await expect(warned.getByRole("link", { name: first })).toBeVisible();
    await fillCreditSale(page, w);
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(warned).toHaveCount(2, { timeout: 20_000 });
    await expect(warned.filter({ hasText: first })).toHaveCount(1);
  });

  test("a taxed item sold to a customer with his own price list posts at the server's total (E4-C1)", async ({ page }) => {
    const w = await world(page);
    const unit = must(await w.owner.from("units").select("id").eq("company_id", w.companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
    const list = must(await w.owner.from("price_lists").select("id").eq("company_id", w.companyId).eq("is_default", true).single(), "price list") as { id: string };
    const wh = must(await w.owner.from("warehouses").select("code").eq("company_id", w.companyId).eq("kind", "normal").single(), "warehouse") as { code: string };
    const tax = must(await w.owner.rpc("tax_upsert", { p_company_id: w.companyId, p_tax: { name_ar: "ضريبة 15", rate: 15, is_inclusive: false } }), "tax_upsert") as { id: string };
    // a list of this customer's own: onboarding already gives every company «جملة», and a list's name is unique in its company
    // (price_lists unique (company_id, name_ar) → DUPLICATE), so the fixture's list carries a stamp of its own
    const wholesale = must(await w.owner.rpc("price_list_upsert", { p_company_id: w.companyId, p_price_list: { name_ar: `جملة العميل ${stamp().slice(-6)}` } }), "price_list_upsert") as { id: string };
    const code = `TAX${stamp().slice(-6)}`;
    must(await w.owner.rpc("item_upsert", { p_company_id: w.companyId, p_item: {
      code, name_ar: "زيت السمسم", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false, tax_id: tax.id,
      units: [{ unit_id: unit.id, factor: 1 }],
      prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }, { price_list_id: wholesale.id, unit_id: unit.id, price: 4000 }],
    } }), "item_upsert");
    must(await w.owner.rpc("opening_stock_apply", { p_company_id: w.companyId, p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "10", unit_cost: "2000" }] }), "opening");
    must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { id: w.customer.id, price_list_id: wholesale.id } }), "customer list");

    await page.goto(`/${w.companyId}/sales/new`);
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill(code);
    await picker.press("Enter");
    // the cash customer: the default list (5,000) + 15% = 5,750
    await expect(page.getByTestId("sale-total")).toContainText("5,750");
    // the customer's own list is read again when he is chosen: 4,000 + 600 tax = 4,600, and the form says the price changed
    await pickOption(selectField(page, "العميل"), w.customer.code, w.customer.name);
    await expect(page.getByTestId("sale-total")).toContainText("4,600");
    await expect(page.getByText(/حسب قائمة أسعار هذا العميل/)).toBeVisible();
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await expect(page.getByTestId("invoice-total")).toContainText("4,600");
    // nothing left behind: one posted invoice, no draft
    const docs = must(await w.owner.from("sales_invoices").select("status").eq("company_id", w.companyId), "invoices") as { status: string }[];
    expect(docs.map((d) => d.status)).toEqual(["posted"]);
  });

  test("a double click on «اعتمد البيع» makes one invoice; it shows in «الديون» and the reminder carries a link that shows only it", async ({ page, browser }) => {
    const w = await world(page);
    await fillCreditSale(page, w);
    await page.getByRole("button", { name: "اعتمد البيع" }).dblclick();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    await expect(page.getByTestId("invoice-total")).toContainText("10,000");
    const invoices = must(await w.owner.from("sales_invoices").select("id,number,status").eq("company_id", w.companyId), "invoices") as { id: string; number: string; status: string }[];
    expect(invoices).toHaveLength(1);
    expect(invoices[0].status).toBe("posted");

    // «الديون»: the customer owes the invoice; «ذكّر بالدين» opens wa.me/2499… with a message that holds his STATEMENT link (T7-C; the statement
    // itself is statement-share.spec.ts)
    await page.goto(`/${w.companyId}/sales/debts`);
    const row = page.getByTestId(`debt-${w.customer.code}`);
    await expect(row).toContainText(w.customer.name);
    await expect(row).toContainText("10,000");
    await page.context().route("https://wa.me/**", (r) => r.fulfill({ body: "whatsapp" }));
    const [popup] = await Promise.all([page.waitForEvent("popup"), clickHydrated(row.getByRole("button", { name: "ذكّر بالدين" }))]);
    // the window opens inside the click (empty) and gets the wa.me address once the link is ready (E4-I8)
    await popup.waitForURL(/^https:\/\/wa\.me\//, { timeout: 20_000 });
    const wa = new URL(popup.url());
    expect(wa.host).toBe("wa.me");
    expect(wa.pathname).toMatch(/^\/2499\d{8}$/);
    const text = wa.searchParams.get("text") ?? "";
    const link = text.match(/https?:\/\/\S+\/share\/[A-Za-z0-9_-]+/)?.[0];
    expect(link, text).toBeTruthy();

    // the link without a session: the statement, read-only, and nothing of the app
    const anon = await browser.newContext();
    const guest = await anon.newPage();
    await guest.goto(link!);
    await expect(guest.getByRole("heading", { level: 1 })).toContainText("كشف حساب حتى");
    await expect(guest.getByText("محمد أحمد").first()).toBeVisible();
    await expect(guest.getByRole("navigation")).toHaveCount(0);
    await expect(guest.locator(`a[href*='${w.companyId}']`)).toHaveCount(0);
    await expect(guest.getByText("3,000")).toHaveCount(0); // no cost
    await guest.goto(`${link}?lang=both`);
    await expect(guest.getByText("Customer", { exact: false }).first()).toBeVisible();
    await anon.close();
  });

  // T004 follow-ups Task 5 (Review Focus 4): the image uploaded with a bank payment still uploads under the tightened select policy, and the
  // saved invoice opens it through a 60-second signed link. (Another branch's image is refused by the policy: pgTAP att_01..06.)
  test("upload a Bankak image, post, open it from the invoice", async ({ page }) => {
    const w = await world(page);
    const branch = must(await w.owner.from("branches").select("id").eq("company_id", w.companyId).limit(1).single(), "branch") as { id: string };
    must(await w.owner.rpc("cash_account_upsert", { p_company_id: w.companyId, p_cash_account: { kind: "bank", branch_id: branch.id, name: "بنك الخرطوم" } }), "bank account");
    await page.goto(`/${w.companyId}/sales/new`);
    await pickOption(selectField(page, "العميل"), w.customer.code, w.customer.name);
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill(w.itemCode);
    await picker.press("Enter");
    await page.getByLabel("الكمية أرز النيل 1 كيلو", { exact: true }).fill("2");
    await expect(page.getByTestId("sale-total")).toContainText("10,000");
    await page.getByRole("combobox", { name: "طريقة الدفع" }).selectOption("bank");
    const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==", "base64");
    await page.locator("input[type=file]").setInputFiles({ name: "bankak.png", mimeType: "image/png", buffer: png });
    await expect(page.getByText("أُرفقت الصورة")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const [popup] = await Promise.all([page.waitForEvent("popup"), page.getByRole("button", { name: "افتح الصورة" }).click()]);
    await popup.waitForURL(/\/storage\/v1\/object\/sign\/payment-attachments\//, { timeout: 20_000 });
  });
});
