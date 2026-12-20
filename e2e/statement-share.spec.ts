import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T7-C Task 10 against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips). Written for CI; not run
// where it was written (no browser or database there). A credit sale puts the customer in «الديون»; «ذكّر بالدين» opens WhatsApp with his
// STATEMENT link (frozen at that moment, «كما في <today>»); the link opens without a session on a phone and shows the statement and nothing
// of the app or the customer's phone; the same link goes with «أرسل الرصيد واتساب» (and not with a period of the user's own); cancelling it
// from the statement page makes the link «غير صالح»; and after the link limit the balance still goes out as text with one calm line.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const PHONE = { width: 390, height: 844 };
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

/** An owner with a company, an item sold at 5,000 with 100 in stock, and a credit customer with a Sudanese phone (as sales.spec.ts). */
async function world(page: Page): Promise<World> {
  const email = testEmail("statement-owner");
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

/** A sale of 2 of the item (10,000) to the customer, all on credit, posted. */
async function creditSale(page: Page, w: World) {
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
  await page.getByRole("button", { name: "اعتمد البيع" }).click();
  await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}\?saved=1$/, { timeout: 20_000 });
}

/** The text of the wa.me address the popup was pointed at (wa.me itself is answered here, never the live site). */
async function whatsappText(popup: Page): Promise<{ path: string; text: string }> {
  await popup.waitForURL(/^https:\/\/wa\.me\//, { timeout: 20_000 });
  const wa = new URL(popup.url());
  expect(wa.host).toBe("wa.me");
  return { path: wa.pathname, text: wa.searchParams.get("text") ?? "" };
}

/** A member the owner invites with a role on the main branch only (so NOT every branch), signed up and accepted in a phone context of his own (as hr.spec.ts). */
async function branchMember(owner: Page, browser: Browser, companyId: string, role: string): Promise<Page> {
  const email = testEmail(role);
  await owner.goto(`/${companyId}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption(role);
  await owner.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await owner.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await owner.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const page = await (await browser.newContext({ viewport: PHONE, isMobile: true, hasTouch: true })).newPage();
  await page.goto(link);
  await page.getByRole("link", { name: "أنشئ حساباً" }).click();
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.getByRole("button", { name: "اقبل الدعوة" }).click();
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return page;
}

const linkOf = (text: string) => text.match(/https?:\/\/\S+\/share\/[A-Za-z0-9_-]+/)?.[0];

test.describe("statement link", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("«ذكّر بالدين» sends the statement link; it opens on a phone without a session; «أرسل الرصيد» sends it too; cancelling it makes it invalid", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    await creditSale(page, w);
    await page.context().route("https://wa.me/**", (r) => r.fulfill({ body: "whatsapp" }));

    // «الديون»: «ذكّر بالدين» opens WhatsApp with the customer's number, what he owes and the statement link
    await page.goto(`/${w.companyId}/sales/debts`);
    const row = page.getByTestId(`debt-${w.customer.code}`);
    await expect(row).toContainText("10,000");
    const [popup] = await Promise.all([page.waitForEvent("popup"), clickHydrated(row.getByRole("button", { name: "ذكّر بالدين" }))]);
    const wa = await whatsappText(popup);
    expect(wa.path).toMatch(/^\/2499\d{8}$/);
    expect(wa.text).toContain("محمد أحمد");
    expect(wa.text).toContain("10,000");
    expect(wa.text).toContain("كشف حسابك");
    const link = linkOf(wa.text);
    expect(link, wa.text).toBeTruthy();

    // the link, on a phone, without a session: the statement as of today, a fixed copy, and nothing of the app or of the customer's details
    const guestContext = await browser.newContext({ viewport: PHONE, isMobile: true, hasTouch: true });
    const guest = await guestContext.newPage();
    await guest.goto(link!);
    await expect(guest.getByRole("heading", { level: 1 })).toContainText("كشف حساب حتى");
    await expect(guest.getByText("كما في", { exact: true })).toBeVisible();
    await expect(guest.getByText("نسخة ثابتة من كشف حسابك")).toBeVisible();
    await expect(guest.getByText("محمد أحمد").first()).toBeVisible();
    await expect(guest.getByTestId("statement-closing")).toContainText("10,000");
    await expect(guest.getByText("لا يغطي كل حسابك")).toHaveCount(0); // a whole-account statement, never refused as partial
    await expect(guest.getByText("0912345678")).toHaveCount(0);
    await expect(guest.getByRole("navigation")).toHaveCount(0);
    await expect(guest.locator(`a[href*='${w.companyId}']`)).toHaveCount(0);
    expect(await guest.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(PHONE.width);
    await guest.goto(`${link}?lang=both`);
    await expect(guest.getByRole("heading", { level: 1 })).toContainText("Account statement as of");

    // «أرسل الرصيد واتساب» on the statement page sends a statement link too; with a period of his own it sends the balance as text only
    const statementPage = `/${w.companyId}/sales/customers/${w.customer.id}/statement`;
    await page.goto(statementPage);
    const [popup2] = await Promise.all([page.waitForEvent("popup"), clickHydrated(page.getByRole("button", { name: "أرسل الرصيد واتساب" }))]);
    const sent = await whatsappText(popup2);
    expect(sent.text).toContain("10,000");
    expect(linkOf(sent.text), sent.text).toBeTruthy();
    await page.goto(`${statementPage}?from=2020-01-01`);
    const [popup3] = await Promise.all([page.waitForEvent("popup"), clickHydrated(page.getByRole("button", { name: "أرسل الرصيد واتساب" }))]);
    const custom = await whatsappText(popup3);
    expect(custom.text).toContain("10,000");
    expect(custom.text).not.toContain("/share/");
    await expect(page.getByText("مع فترة مخصصة يُرسل الرصيد نصاً فقط")).toBeVisible();

    // «ألغِ الرابط» on the statement page: the link the customer holds is no longer valid
    await page.goto(statementPage);
    await clickHydrated(page.getByRole("button", { name: "ألغِ الرابط", exact: true }));
    await page.getByRole("button", { name: "نعم، ألغِ الرابط", exact: true }).click();
    await expect(page.getByText("أُلغي الرابط: لم يعد يفتح المستند")).toBeVisible({ timeout: 20_000 });
    await guest.goto(link!);
    await expect(guest.getByRole("heading", { name: "الرابط غير صالح" })).toBeVisible();
    await guestContext.close();
  });

  test("after the link limit the balance still goes out as text, with one calm line and no error", async ({ page }) => {
    test.setTimeout(180_000);
    const w = await world(page);
    // 30 links per 10 minutes per user, every call counted (the server refuses the next one with RATE_LIMITED)
    let limited = false;
    for (let n = 0; n < 40 && !limited; n++) {
      const r = await w.owner.rpc("share_link_create", { p_company_id: w.companyId, p_doc_type: "customer_statement", p_doc_id: w.customer.id });
      limited = r.error?.message === "RATE_LIMITED" || r.error?.code === "PT429";
    }
    expect(limited, "the server refused the burst").toBe(true);
    await page.context().route("https://wa.me/**", (r) => r.fulfill({ body: "whatsapp" }));
    await page.goto(`/${w.companyId}/sales/customers/${w.customer.id}/statement`);
    const [popup] = await Promise.all([page.waitForEvent("popup"), clickHydrated(page.getByRole("button", { name: "أرسل الرصيد واتساب" }))]);
    const sent = await whatsappText(popup);
    expect(sent.path).toMatch(/^\/2499\d{8}$/);
    expect(sent.text).toContain("محمد أحمد");
    expect(sent.text).not.toContain("/share/");
    await expect(page.getByText("بلغتَ حدّ روابط الكشوف مؤقتاً")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByText("تعذّر تجهيز الرابط الآن")).toHaveCount(0);
    await expect(page.getByText("أنشأت روابط كشوف كثيرة")).toHaveCount(0);
  });

  test("a member of one branch only is told the statement link is not his to send, and his reminder still goes out as text with no link and no error", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    await creditSale(page, w);
    const member = await branchMember(page, browser, w.companyId, "branch_manager");
    await member.context().route("https://wa.me/**", (r) => r.fulfill({ body: "whatsapp" }));

    await member.goto(`/${w.companyId}/sales/debts`);
    const row = member.getByTestId(`debt-${w.customer.code}`);
    await expect(row).toContainText("10,000");
    // said before he clicks
    await expect(member.getByText("رابط كشف الحساب لا يرسله إلا من يعمل على كل الفروع")).toBeVisible();
    const [popup] = await Promise.all([member.waitForEvent("popup"), clickHydrated(row.getByRole("button", { name: "ذكّر بالدين" }))]);
    const wa = await whatsappText(popup);
    expect(wa.path).toMatch(/^\/2499\d{8}$/);
    expect(wa.text).toContain("محمد أحمد");
    expect(wa.text).toContain("10,000");
    expect(wa.text).not.toContain("/share/");
    await expect(member.getByText("لم نجد هذا العميل")).toHaveCount(0);
    await expect(member.getByText("تعذّر تجهيز الرابط الآن")).toHaveCount(0);

    // the statement page: the same notice, the balance goes as text, and no «ألغِ الرابط» that could only fail
    await member.goto(`/${w.companyId}/sales/customers/${w.customer.id}/statement`);
    await expect(member.getByText("رابط كشف الحساب لا يرسله إلا من يعمل على كل الفروع")).toBeVisible();
    await expect(member.getByRole("button", { name: "ألغِ الرابط", exact: true })).toHaveCount(0);
    const [popup2] = await Promise.all([member.waitForEvent("popup"), clickHydrated(member.getByRole("button", { name: "أرسل الرصيد واتساب" }))]);
    const sent = await whatsappText(popup2);
    expect(sent.text).toContain("10,000");
    expect(sent.text).not.toContain("/share/");
    await expect(member.getByText("لم نجد هذا العميل")).toHaveCount(0);
  });
});
