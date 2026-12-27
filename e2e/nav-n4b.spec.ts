import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// Nav round N4b: the POS shifts and their Z report (with a supervisor's online close, O41), «ألغِ الرابط» on a document, and the audit log,
// against a real database (CI: local stack). NOT RUN in the implementer's environment (no Supabase stack): every locator was read against
// the components' accessible names. The till's hand-over is in pos-offline.spec.ts.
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

type World = { companyId: string; owner: SupabaseClient };

async function world(page: Page): Promise<World> {
  const email = testEmail("n4b-owner");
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
  return { companyId, owner };
}

/** An item sold at 5,000 with 100 in stock; returns its code. */
async function withItem(w: World): Promise<string> {
  const wh = must(await w.owner.from("warehouses").select("code").eq("company_id", w.companyId).eq("kind", "normal").single(), "warehouse") as { code: string };
  const unit = must(await w.owner.from("units").select("id").eq("company_id", w.companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await w.owner.from("price_lists").select("id").eq("company_id", w.companyId).eq("is_default", true).single(), "price list") as { id: string };
  const itemCode = `RIC${stamp().slice(-6)}`;
  must(await w.owner.rpc("item_upsert", { p_company_id: w.companyId, p_item: {
    code: itemCode, name_ar: "أرز النيل 1 كيلو", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
  } }), "item_upsert");
  must(await w.owner.rpc("opening_stock_apply", { p_company_id: w.companyId, p_rows: [{ warehouse_code: wh.code, item_code: itemCode, unit: "حبة", qty: "100", unit_cost: "3000" }] }), "opening");
  return itemCode;
}

test.describe("nav round N4b screens", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("POS shifts: an open shift's X report, closed online by the supervisor, then its Z report with who closed it", async ({ page }) => {
    const w = await world(page);
    const wh = must(await w.owner.from("warehouses").select("branch_id").eq("company_id", w.companyId).eq("kind", "normal").single(), "warehouse") as { branch_id: string };
    const reg = must(await w.owner.rpc("terminal_register", { p_company_id: w.companyId, p_branch_id: wh.branch_id, p_name: "الكاشير 1", p_fingerprint: `fp-${stamp()}` }), "terminal_register") as { id: string };
    must(await w.owner.rpc("terminal_approve", { p_company_id: w.companyId, p_terminal_id: reg.id }), "terminal_approve");
    // the list starts empty, says what it is for, and offers the till
    await page.goto(`/${w.companyId}/sales/pos-shifts`);
    await expect(page.getByRole("heading", { name: "ورديات نقطة البيع" })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByText(/لا توجد ورديات بعد/)).toBeVisible();
    must(await w.owner.rpc("pos_shift_open", { p_company_id: w.companyId, p_terminal_id: reg.id, p_opening_cash: 1000 }), "pos_shift_open");
    await page.reload();
    const table = page.getByRole("table", { name: "ورديات نقطة البيع" });
    await expect(table.getByText("مفتوحة")).toBeVisible();
    await table.getByRole("link").first().click();
    await expect(page.getByRole("heading", { name: "تقرير X (الوردية ما زالت مفتوحة)" })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole("button", { name: "اطبع 80 ملم" })).toBeVisible();
    await expect(page.getByRole("button", { name: "اطبع A4" })).toBeVisible();
    // the owner holds pos.sync.resolve: he closes the shift here (asked twice)
    await page.getByLabel("النقد المعدود في الدرج").fill("950");
    await page.getByRole("button", { name: "أقفل الوردية" }).click();
    await expect(page.getByText(/سيُقفل هذا الوردية باسمك الآن/)).toBeVisible();
    await page.getByRole("button", { name: "نعم، أقفل الوردية" }).click();
    await expect(page.getByRole("heading", { name: "تقرير Z للوردية" })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByTestId("shift-over-short")).toContainText("50");
    const z = page.getByRole("table", { name: "تقرير Z للوردية" });
    await expect(z.getByText("مردود نقداً من الدرج")).toBeVisible();
    await expect(z.getByText("نقد وصل بعد الإقفال")).toBeVisible();
    // reachable from the POS review board and the sales reports
    await page.goto(`/${w.companyId}/sales/pos-review`);
    // the board's own link (the side menu has «ورديات نقطة البيع» too)
    await expect(page.getByRole("main").getByRole("link", { name: "ورديات نقطة البيع" })).toHaveAttribute("href", new RegExp(`/${w.companyId}/sales/pos-shifts`));
    await page.goto(`/${w.companyId}/sales/reports`);
    await expect(page.getByRole("link", { name: "تقارير الورديات (Z)" })).toHaveAttribute("href", `/${w.companyId}/sales/pos-shifts`);
  });

  test("«ألغِ الرابط»: nothing to cancel before a send; after the WhatsApp send the link is cancelled and stops opening", async ({ page }) => {
    const w = await world(page);
    const itemCode = await withItem(w);
    must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "ليلى آدم", currency: "SDG", phone: "0912345678" } }), "customer");
    await page.goto(`/${w.companyId}/sales/new`);
    await pickOption(selectField(page, "العميل"), "ليلى آدم");
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await picker.fill(itemCode);
    await picker.press("Enter");
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    await page.getByRole("button", { name: "ألغِ الرابط" }).click();
    await expect(page.getByText(/يتوقف عن فتحه فوراً/)).toBeVisible();
    await page.getByRole("button", { name: "نعم، ألغِ الرابط" }).click();
    await expect(page.getByText(/لا يوجد رابط فعّال لهذا المستند/)).toBeVisible({ timeout: 15_000 });
    // a send makes a link (wa.me answered here, never the live site)
    let sent = "";
    await page.context().route("https://wa.me/**", (r) => {
      sent = r.request().url();
      return r.fulfill({ body: "" });
    });
    const popup = page.waitForEvent("popup");
    await page.getByRole("button", { name: "إرسال واتساب" }).click();
    // the window opens inside the click (empty) and gets the wa.me address once the link is ready (E4-I8): closed only after that
    const wa = await popup;
    await wa.waitForURL(/^https:\/\/wa\.me\//, { timeout: 20_000 });
    await wa.close();
    await expect.poll(() => sent).toMatch(/^https:\/\/wa\.me\//);
    const link = (new URL(sent).searchParams.get("text") ?? "").match(/https?:\/\/\S+\/share\/[A-Za-z0-9_-]+/)?.[0];
    expect(link).toBeTruthy();
    await page.getByRole("button", { name: "ألغِ الرابط" }).click();
    await page.getByRole("button", { name: "نعم، ألغِ الرابط" }).click();
    await expect(page.getByText(/أُلغي الرابط: لم يعد يفتح المستند/)).toBeVisible({ timeout: 15_000 });
    const shared = await page.context().newPage();
    await shared.goto(new URL(link!).pathname);
    await expect(shared.getByText("ليلى آدم")).toHaveCount(0);
    await shared.close();
  });

  test("the audit log lists the company's operations with filters and is in the settings menu", async ({ page }) => {
    const w = await world(page);
    must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "عميل التدقيق", currency: "SDG" } }), "customer");
    await page.goto(`/${w.companyId}/settings`);
    // the hub's card and the menu's entry are two things: the server draws the first, the browser the second (PR #61: it showed its key)
    await expect(page.getByRole("main").getByRole("link", { name: /سجل التدقيق/ })).toBeVisible();
    const menu = page.getByRole("navigation", { name: "التنقل الرئيسي" });
    await expect(menu).not.toContainText(/[a-z]+\.[a-z]+/i);
    await menu.getByRole("link", { name: "سجل التدقيق", exact: true }).click();
    await expect(page.getByRole("heading", { name: "سجل التدقيق" })).toBeVisible({ timeout: 20_000 });
    // T014-5: one line per operation, in words, with the record's page
    const lines = page.getByTestId(/^audit-\d+$/);
    await expect(lines.filter({ hasText: "إضافة العميل عميل التدقيق" })).toHaveCount(1);
    await expect(lines.filter({ hasText: "إنشاء الشركة" })).toHaveCount(1);
    await expect(page.getByRole("main")).not.toContainText(/[a-z]+_[a-z]+/);
    await page.getByLabel("نوع العملية").selectOption("customers");
    await page.getByRole("button", { name: "اعرض" }).click();
    await expect(page).toHaveURL(/table=customers/);
    await expect(lines).toHaveCount(1);
    await lines.getByRole("link", { name: "عميل التدقيق" }).click();
    await expect(page).toHaveURL(/\/sales\/customers\/[0-9a-f-]{36}/);
    await expect(page.getByRole("heading", { name: /عميل التدقيق/ }).first()).toBeVisible({ timeout: 20_000 });
  });

  // Owner's test, 27 Dec: the page sends the date field's own text (day/month/year), which the log's filter refused
  test("the audit log applies two dates typed in the page", async ({ page }) => {
    const w = await world(page);
    must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "عميل التاريخ", currency: "SDG" } }), "customer");
    const day = (offset: number) => new Intl.DateTimeFormat("en-GB", { timeZone: "Africa/Khartoum", day: "2-digit", month: "2-digit", year: "numeric" })
      .format(new Date(Date.now() + offset * 86_400_000));
    await page.goto(`/${w.companyId}/settings/audit`);
    const from = page.getByRole("textbox", { name: "من تاريخ" }), to = page.getByRole("textbox", { name: "إلى تاريخ" });
    const lines = page.getByTestId(/^audit-\d+$/);
    const apply = async (a: string, b: string) => {
      await from.fill("");
      await from.pressSequentially(a.replaceAll("/", ""));
      await to.fill("");
      await to.pressSequentially(b.replaceAll("/", ""));
      await page.getByRole("button", { name: "اعرض" }).click();
      await expect(page).toHaveURL(new RegExp(`from=${encodeURIComponent(a)}&to=${encodeURIComponent(b)}`));
      await expect(from).toHaveValue(a);
      await expect(to).toHaveValue(b);
    };
    const refused = page.getByText(/اكتب التاريخ بالشكل|تُجوهل عامل تصفية/);
    await apply(day(-1), day(0));
    await expect(lines.filter({ hasText: "إضافة العميل عميل التاريخ" })).toHaveCount(1);
    await expect(refused).toHaveCount(0);
    // days before the company existed: nothing, so the dates did reach the read
    await apply("01/01/2020", "02/01/2020");
    await expect(lines).toHaveCount(0);
    await expect(refused).toHaveCount(0);
  });
});
