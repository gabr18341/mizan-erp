import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// Nav round N4a: the screens built from the N5 / N6 contracts, against a real database (CI: local stack). NOT RUN in the implementer's
// environment (no Supabase stack): every locator was read against the components' accessible names.
// - a customer's opening balance on his page; the collect screen names it; the receipt shows what it settled;
// - account mappings; returns and receipts lists; company settings (scale label test); POS quick buttons; the approval PIN change.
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

type World = { companyId: string; owner: SupabaseClient; email: string };

async function world(page: Page): Promise<World> {
  const email = testEmail("n4a-owner");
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
  void email;
  const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await owner.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  return { companyId, owner, email };
}

/** An item sold at 5,000 with 100 in stock (the sale and return paths). */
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

test.describe("nav round N4a screens", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("an opening balance entered on the customer's page is named by the collect screen and shown on its receipt", async ({ page }) => {
    const w = await world(page);
    const c = must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "سلوى حسن", currency: "SDG", payment_terms_days: 30 } }), "customer") as { id: string };
    await page.goto(`/${w.companyId}/sales/customers/${c.id}`);
    await expect(page.getByRole("heading", { name: "الرصيد الافتتاحي" })).toBeVisible();
    await page.getByLabel("المبلغ 1 (SDG)").fill("1200");
    await page.getByLabel("رقم الفاتورة القديمة (اختياري)").first().fill("Q-17");
    await page.getByRole("button", { name: "سجّل الرصيد الافتتاحي" }).click();
    await expect(page.getByText("سُجّل الرصيد الافتتاحي، ويظهر في كشف الحساب والديون.")).toBeVisible({ timeout: 20_000 });
    // a negative opening (an advance) is refused with the plain explanation (O40) — the form is gone now; the server answer is unit-tested

    await page.goto(`/${w.companyId}/sales/collect?customer=${c.id}`);
    await page.getByRole("radio", { name: "أختار الديون التي يسدّدها" }).check();
    await page.getByRole("checkbox", { name: "سدّد رصيد افتتاحي — Q-17" }).check();
    await page.getByLabel("المبلغ لـرصيد افتتاحي — Q-17").fill("500");
    await page.getByLabel("المبلغ", { exact: true }).fill("800");
    await expect(page.getByTestId("collect-reconcile")).toContainText("300");
    await page.getByRole("button", { name: "سجّل التحصيل" }).click();
    await page.getByRole("link", { name: "افتح سند القبض" }).click({ timeout: 20_000 });
    await expect(page).toHaveURL(/\/sales\/receipts\/[0-9a-f-]{36}$/);
    // the collect page is kept alive but hidden (cacheComponents / Activity) and lists the same debt: the receipt's own lines are the visible ones
    await expect(page.getByText("رصيد افتتاحي — Q-17").filter({ visible: true })).toBeVisible();
    await expect(page.getByText("سداد رصيد سابق / على الحساب").filter({ visible: true })).toBeVisible();
    await expect(page.getByRole("button", { name: "اطبع A4" })).toBeVisible();
    await page.goto(`/${w.companyId}/sales/receipts`);
    // the receipt's own page stays alive but hidden with its «receipt-…» figure: a visible row of the list
    await expect(page.locator("[data-testid^=\"receipt-\"]").filter({ visible: true }).first()).toBeVisible();
  });

  test("account mappings list the keys and the owner changes one", async ({ page }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}/accounting`);
    await page.getByRole("link", { name: /^ربط الحسابات/ }).first().click();
    await expect(page).toHaveURL(new RegExp(`/${w.companyId}/accounting/mappings$`));
    await expect(page.getByTestId("mapping-sales")).toBeVisible();
    await expect(page.getByTestId("mapping-interbranch")).toContainText("حساب ثابت يستعمله النظام");
    await page.getByTestId("mapping-rounding").getByRole("button", { name: /غيّر الحساب/ }).click();
    const dialog = page.getByRole("dialog");
    await expect(dialog.getByLabel("الحساب")).toBeVisible();
    await dialog.getByRole("button", { name: "احفظ" }).click();
    await expect(page.getByText(/رُبط حساب «فروق التقريب»/)).toBeVisible({ timeout: 20_000 });
  });

  test("the returns list explains where a return starts", async ({ page }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}/sales/returns`);
    await expect(page.getByText(/لا مرتجعات بعد/)).toBeVisible();
    await expect(page.getByRole("link", { name: "مرتجع جديد — اختر الفاتورة" }).first()).toBeVisible();
  });

  test("company settings: a scale label is tested with the till's reader, and the receipt is saved", async ({ page }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}/settings/company`);
    await page.getByLabel("جرّب ملصقاً").fill("2000123015002");
    await expect(page.getByText("رمز الصنف 123، الوزن 1.500 كيلو.")).toBeVisible();
    await page.getByLabel("عرض الورق").selectOption("58");
    await page.getByRole("button", { name: "احفظ الإيصال" }).click();
    await expect(page.getByText("حُفظ.")).toBeVisible({ timeout: 20_000 });
    const st = must(await w.owner.from("companies").select("settings").eq("id", w.companyId).single(), "settings") as { settings: { receipt?: { width?: number } } };
    expect(st.settings.receipt?.width).toBe(58);
  });

  test("the owner sets a first approval PIN, then changes it with the current one", async ({ page }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}/settings/approval-pin`);
    await expect(page.getByTestId("approval-pin-state")).toHaveText("لم تضبط رمز موافقات بعد.");
    await page.getByLabel("رمز الموافقات الجديد").fill("4821");
    await page.getByLabel("أعد كتابة الرمز").fill("4821");
    await page.getByRole("button", { name: "احفظ الرمز" }).click();
    await expect(page.getByTestId("approval-pin-state")).toHaveText("لك رمز موافقات. لتغييره أو حذفه اكتب رمزك الحالي.", { timeout: 20_000 });
    await page.getByLabel("الرمز الحالي").fill("1111");
    await page.getByLabel("رمز الموافقات الجديد").fill("5932");
    await page.getByLabel("أعد كتابة الرمز").fill("5932");
    await page.getByRole("button", { name: "غيّر الرمز" }).click();
    await expect(page.getByText("الرمز الحالي غير صحيح.")).toBeVisible({ timeout: 20_000 });
    await page.getByLabel("الرمز الحالي").fill("4821");
    await page.getByLabel("رمز الموافقات الجديد").fill("5932");
    await page.getByLabel("أعد كتابة الرمز").fill("5932");
    await page.getByRole("button", { name: "غيّر الرمز" }).click();
    await expect(page.getByText("تغيّر رمز الموافقات. اكتب الرمز الجديد في نافذة الموافقة.")).toBeVisible({ timeout: 20_000 });
    void w;
  });

  test("a negative opening is refused with the plain explanation under its line, and the owner undoes a posted opening with a reason", async ({ page }) => {
    const w = await world(page);
    const c = must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "حامد يوسف", currency: "SDG" } }), "customer") as { id: string };
    await page.goto(`/${w.companyId}/sales/customers/${c.id}`);
    await page.getByLabel("المبلغ 1 (SDG)").fill("-50");
    await page.getByRole("button", { name: "سجّل الرصيد الافتتاحي" }).click();
    await expect(page.getByText("الرصيد الافتتاحي دين على العميل فقط (مبلغ أكبر من صفر). ما دفعه مقدماً يُسجَّل سند تحصيل على الحساب.")).toBeVisible({ timeout: 20_000 });
    await page.getByLabel("المبلغ 1 (SDG)").fill("750");
    await page.getByRole("button", { name: "سجّل الرصيد الافتتاحي" }).click();
    await expect(page.getByText("سُجّل الرصيد الافتتاحي، ويظهر في كشف الحساب والديون.")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("button", { name: "تراجع عن الرصيد الافتتاحي" }).click();
    const dialog = page.getByRole("dialog", { name: "التراجع عن الرصيد الافتتاحي" });
    await dialog.getByLabel("سبب التراجع").fill("أُدخل المبلغ خطأ");
    await dialog.getByRole("button", { name: "نعم، تراجع" }).click();
    await expect(page.getByText("تم التراجع عن الرصيد الافتتاحي. تستطيع إدخاله من جديد.")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByLabel("المبلغ 1 (SDG)")).toBeVisible();
  });

  test("a return opens its own document, which prints and is listed under «المرتجعات»", async ({ page }) => {
    const w = await world(page);
    const itemCode = await withItem(w);
    const c = must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "منى عثمان", currency: "SDG", phone: "0912345678" } }), "customer") as { id: string };
    await page.goto(`/${w.companyId}/sales/new`);
    await page.getByRole("combobox", { name: "العميل" }).selectOption(c.id);
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill(itemCode);
    await picker.press("Enter");
    await expect(page.getByTestId("sale-total")).toContainText("5,000");
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}\?saved=1$/, { timeout: 20_000 });
    await page.getByRole("link", { name: "مرتجع من هذه الفاتورة" }).click();
    await page.getByLabel("الكمية المرتجعة أرز النيل 1 كيلو").fill("1");
    await page.getByLabel("طريقة رد المبلغ").selectOption("cash");
    await page.getByRole("button", { name: "سجّل المرتجع" }).click();
    await expect(page).toHaveURL(/\/sales\/returns\/[0-9a-f-]{36}\?saved=1$/, { timeout: 20_000 });
    await expect(page.getByText("سُجّل المرتجع.")).toBeVisible();
    await expect(page.getByTestId("return-total")).toContainText("5,000");
    await expect(page.getByRole("button", { name: "اطبع A4" })).toBeVisible();
    await expect(page.getByRole("button", { name: "إرسال واتساب" })).toBeEnabled();
    await page.goto(`/${w.companyId}/sales/returns`);
    // the return's own page stays alive but hidden with its «return-…» figure: a visible row of the list
    await expect(page.locator("[data-testid^=\"return-\"]").filter({ visible: true }).first()).toBeVisible();
  });

  test("a company WhatsApp text without {link} is refused; one with it is saved and the invoice's send uses it", async ({ page }) => {
    const w = await world(page);
    const itemCode = await withItem(w);
    await page.goto(`/${w.companyId}/settings/company`);
    const invoiceText = page.getByLabel("الفاتورة", { exact: true });
    await invoiceText.fill("شكراً لتعاملكم معنا يا {customer_name}");
    await expect(page.getByText(/لا بد أن يحوي نص هذا المستند \{link\}/)).toBeVisible();
    await expect(page.getByRole("button", { name: "احفظ الرسائل" })).toBeDisabled();
    await invoiceText.fill("شكراً لتعاملكم معنا يا {customer_name}: {link}");
    await expect(page.getByTestId("preview-invoice")).toContainText("شكراً لتعاملكم معنا يا أحمد محمد");
    await page.getByRole("button", { name: "احفظ الرسائل" }).click();
    await expect(page.getByText("حُفظ.")).toBeVisible({ timeout: 20_000 });

    const c = must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "ليلى آدم", currency: "SDG", phone: "0912345678" } }), "customer") as { id: string };
    await page.goto(`/${w.companyId}/sales/new`);
    await page.getByRole("combobox", { name: "العميل" }).selectOption(c.id);
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await picker.fill(itemCode);
    await picker.press("Enter");
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}\?saved=1$/, { timeout: 20_000 });
    // N4a re-review N1: never the live wa.me (it redirects to api.whatsapp.com and re-encodes the text; a runner may have no internet):
    // the address the app produced is caught and answered here, and asserted as the app built it
    let sent = "";
    await page.context().route("https://wa.me/**", (r) => {
      sent = r.request().url();
      return r.fulfill({ body: "" });
    });
    const popup = page.waitForEvent("popup");
    await page.getByRole("button", { name: "إرسال واتساب" }).click();
    const wa = await popup;
    await wa.waitForURL(/^https:\/\/wa\.me\//, { timeout: 20_000 });
    await expect.poll(() => sent).toMatch(/^https:\/\/wa\.me\/249912345678\?text=/);
    const text = new URL(sent).searchParams.get("text") ?? "";
    expect(text).toContain("شكراً لتعاملكم معنا يا ليلى آدم: ");
    expect(text).toContain("/share/");
  });

  test("the quick buttons editor adds an item and saves the branch's list", async ({ page }) => {
    const w = await world(page);
    const itemCode = await withItem(w);
    await page.goto(`/${w.companyId}/settings/terminals`);
    await expect(page.getByRole("heading", { name: "الأزرار السريعة في نقطة البيع" })).toBeVisible();
    await expect(page.getByText(/لا أزرار سريعة لهذا الفرع بعد/)).toBeVisible();
    const picker = page.getByRole("combobox", { name: "أضف زراً — ابحث عن صنف" });
    await picker.fill(itemCode);
    await picker.press("Enter");
    await expect(page.getByTestId("quick-1")).toContainText("أرز النيل 1 كيلو");
    await page.getByLabel("اسم الزر 1 (اختياري)").fill("أرز");
    await page.getByRole("button", { name: "احفظ الأزرار" }).click();
    await expect(page.getByText("حُفظت الأزرار. تظهر على أجهزة الفرع عند تحديثها التالي.")).toBeVisible({ timeout: 20_000 });
    const rows = must(await w.owner.from("pos_quick_buttons").select("label,position").eq("company_id", w.companyId), "buttons") as { label: string; position: number }[];
    expect(rows).toEqual([{ label: "أرز", position: 0 }]);
  });

  test("a revoked device is reinstated from the terminals page", async ({ page }) => {
    const w = await world(page);
    const branch = must(await w.owner.from("branches").select("id").eq("company_id", w.companyId).single(), "branch") as { id: string };
    const reg = must(await w.owner.rpc("terminal_register", { p_company_id: w.companyId, p_branch_id: branch.id, p_fingerprint: crypto.randomUUID(), p_name: "جهاز الكاشير" }), "register") as { id: string };
    must(await w.owner.rpc("terminal_approve", { p_company_id: w.companyId, p_terminal_id: reg.id }), "approve");
    must(await w.owner.rpc("terminal_revoke", { p_company_id: w.companyId, p_terminal_id: reg.id }), "revoke");
    await page.goto(`/${w.companyId}/settings/terminals`);
    await expect(page.getByText("ملغى")).toBeVisible();
    await page.getByRole("button", { name: "أعد تفعيل الجهاز" }).click();
    await expect(page.getByText("معتمد")).toBeVisible({ timeout: 20_000 });
  });

  test("the branch discount limit is set, shown and cleared back to 0%", async ({ page }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}/settings/branches`);
    await page.getByRole("button", { name: "عدّل" }).first().click();
    await page.getByLabel("حد الخصم بلا موافقة (%)").fill("7.5");
    await page.getByRole("button", { name: "احفظ" }).click();
    await expect(page.getByText("حُفظ الفرع")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByText("7.5%")).toBeVisible();
    await page.getByRole("button", { name: "عدّل" }).first().click();
    await page.getByLabel("حد الخصم بلا موافقة (%)").fill("");
    await page.getByRole("button", { name: "احفظ" }).click();
    await expect(page.getByText("0%")).toBeVisible({ timeout: 20_000 });
  });

  test("members: an invite is re-issued and cancelled; another member's approval PIN is cleared, he is suspended and reactivated", async ({ page, browser }) => {
    const w = await world(page);
    const invitedEmail = testEmail("n4a-inv");
    const memberEmail = testEmail("n4a-mem");
    await page.goto(`/${w.companyId}/settings/members`);
    for (const email of [invitedEmail, memberEmail]) {
      await page.getByLabel("البريد الإلكتروني").fill(email);
      await page.getByLabel("الدور").selectOption("cashier");
      await page.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
      await page.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
      await expect(page.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)")).toBeVisible({ timeout: 20_000 });
    }
    const link = await page.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
    const ctx = await browser.newContext();
    const member = await ctx.newPage();
    await member.goto(link);
    await member.getByRole("link", { name: "أنشئ حساباً" }).click();
    await member.getByLabel("البريد الإلكتروني").fill(memberEmail);
    await member.getByLabel("كلمة المرور").fill(PASSWORD);
    await member.getByRole("button", { name: "أنشئ الحساب" }).click();
    await member.getByRole("button", { name: "اقبل الدعوة" }).click();
    await expect(member.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
    await ctx.close();

    await page.goto(`/${w.companyId}/settings/members`);
    const invitedRow = page.getByRole("row", { name: new RegExp(invitedEmail.replace(/[.+]/g, "\\$&")) });
    await expect(invitedRow.getByText(/تنتهي الدعوة في/)).toBeVisible();
    await invitedRow.getByRole("button", { name: "أعد إصدار الدعوة" }).click();
    await invitedRow.getByRole("button", { name: "أكّد" }).click();
    await expect(page.getByText(/صدر رابط دعوة جديد صالح سبعة أيام/)).toBeVisible({ timeout: 20_000 });
    await invitedRow.getByRole("button", { name: "ألغِ الدعوة" }).click();
    await invitedRow.getByRole("button", { name: "أكّد" }).click();
    await expect(page.getByText("أُلغيت الدعوة.")).toBeVisible({ timeout: 20_000 });

    // one «امسح رمز الموافقات»: the other active member's; never on the owner's own row
    await expect(page.getByRole("button", { name: "امسح رمز الموافقات" })).toHaveCount(1);
    const memberRow = page.getByRole("row", { name: new RegExp(memberEmail.replace(/[.+]/g, "\\$&")) });
    await memberRow.getByRole("button", { name: "امسح رمز الموافقات" }).click();
    await memberRow.getByRole("button", { name: "أكّد" }).click();
    await expect(page.getByText("لم يكن لهذا العضو رمز موافقات.")).toBeVisible({ timeout: 20_000 });
    await memberRow.getByRole("button", { name: "أوقف" }).click();
    await memberRow.getByRole("button", { name: "أكّد" }).click();
    await memberRow.getByRole("button", { name: "أعد تفعيل العضو" }).click({ timeout: 20_000 });
    await expect(page.getByText("أُعيد تفعيل العضو؛ يدخل بحسابه كما كان.")).toBeVisible({ timeout: 20_000 });
  });
});
