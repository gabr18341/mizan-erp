import { createClient } from "@supabase/supabase-js";
import { devices, expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { Client } from "pg";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";
import { enrollOnPage, verifyClient } from "./two-step";
import { closeNotices, expectNotice } from "./notice";

// T005 Task 10b: subscriptions and payment requests, the user's whole chain (common.md «سلسلة المستخدم»). The owner sees the renewal banner
// on the dashboard, follows it to «الاشتراك», sends a request with the transfer receipt image; a platform admin approves it in /admin; the
// owner's banner is gone and the request is approved with its receipt. CI only (local Supabase stack, E2E_REQUIRE_SUPABASE=1): the
// platform admin row and the "trial ends in 3 days" date are set with the stack's postgres URL (LOCAL_DB_URL, a CI fixture only: the
// app never uses it). NOT run locally by the implementer. Fix round 1: the receipt is also printed from an emulated phone. Task 10c: a
// downgrade inside the paid period becomes a company credit (nothing to pay), the next renewal uses it and the receipt shows it.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
// a 1x1 PNG: the transfer receipt
const PNG = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==", "base64");

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
  if (!skipReason && !process.env.LOCAL_DB_URL) skipReason = "LOCAL_DB_URL is not set (the platform admin fixture needs the local stack)";
});

async function sql<T = unknown>(text: string, values: unknown[] = []): Promise<T[]> {
  const db = new Client({ connectionString: process.env.LOCAL_DB_URL });
  await db.connect();
  try {
    return (await db.query(text, values)).rows as T[];
  } finally {
    await db.end();
  }
}

async function signUp(browser: Browser, email: string): Promise<Page> {
  const ctx = await browser.newContext();
  const page = await ctx.newPage();
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  return page;
}

test.describe("subscriptions (database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("owner sends a request with the receipt image, the platform approves it, the renewal banner disappears", async ({ browser }) => {
    test.setTimeout(240_000);
    // ------------------------------------------------------------ the platform admin, its prices and its Bankak account
    const adminEmail = testEmail("sub-admin");
    const admin = await signUp(browser, adminEmail);
    await sql("insert into public.platform_admins (user_id) select id from auth.users where email = $1", [adminEmail]);
    // T005 Task 13b: a platform admin works only after the second step: /admin sends him to the setup of an authenticator first;
    // the API client then answers a code of the same authenticator (aal2) before it may call admin_plan_upsert
    await admin.goto("/admin");
    await expect(admin).toHaveURL(/\/two-step\?next=%2Fadmin$/, { timeout: 20_000 });
    const totpSecret = await enrollOnPage(admin);
    await expect(admin).toHaveURL(/\/admin$/, { timeout: 20_000 });
    // signed in only now (final fix wave): every successful TOTP verify makes GoTrue revoke the account's sessions below aal2
    // (auth internal/api/mfa.go, InvalidateSessionsWithAALLessThan), so a password session opened before the setup was gone
    // ("listFactors: Auth session missing!")
    const adminDb = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
    const signed = await adminDb.auth.signInWithPassword({ email: adminEmail, password: PASSWORD });
    if (signed.error) throw new Error(`admin sign-in: ${signed.error.message}`);
    await verifyClient(adminDb, totpSecret);
    // through /admin's own screen: the plan's add-on price and the payment method (account numbers are typed by the owner, never seeded)
    await admin.goto("/admin?tab=plans");
    await admin.getByRole("button", { name: "طريقة دفع جديدة" }).click();
    await admin.getByLabel("الاسم", { exact: true }).fill("بنكك");
    await admin.getByLabel("البنك").fill("بنك الخرطوم");
    await admin.getByLabel("اسم صاحب الحساب").fill("ميزان");
    await admin.getByLabel("رقم الحساب").fill("1234567");
    await admin.getByRole("button", { name: "احفظ" }).first().click();
    await expect(admin.getByText("1234567")).toBeVisible({ timeout: 20_000 });
    // the platform WhatsApp number (production-deploy E3): without it the owner is offered no «أبلغ ميزان» button (fix round 1, m2);
    // final fix wave: the spec never set it, so the button it checks below was never there
    await admin.goto("/admin?tab=settings");
    const settings = admin.locator("form").filter({ has: admin.getByLabel(/رقم واتساب المنصة/) });
    await settings.getByLabel(/رقم واتساب المنصة/).fill("0912345678");
    await closeNotices(admin); // the payment method's «حُفظ» is not this one's
    await settings.getByRole("button", { name: "احفظ" }).click();
    await expectNotice(admin, "success", "حُفظ", { timeout: 20_000 }); // a reload before the answer cancels the save
    await admin.reload();
    await expect(admin.getByLabel(/رقم واتساب المنصة/)).toHaveValue(/912345678$/, { timeout: 20_000 });
    const plan = await adminDb.rpc("admin_plan_upsert", { p_plan: { code: "dukkan", price_monthly: 12, extra_branch_monthly: 5 } });
    expect(plan.error).toBeNull();

    // ------------------------------------------------------------ the owner: a company whose trial ends in 3 days
    const owner = await signUp(browser, testEmail("sub-owner"));
    await owner.getByLabel("اسم الشركة").fill("بقالة الاشتراك");
    await owner.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
    await owner.getByRole("button", { name: "التالي" }).click();
    await owner.getByRole("button", { name: "أنشئ الشركة" }).click();
    await expect(owner).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const companyId = owner.url().split("/").pop()!;
    await sql("update public.companies set trial_ends_at = now() + interval '3 days' where id = $1", [companyId]);
    await owner.reload();

    // from the dashboard: the renewal banner leads to «الاشتراك»
    const banner = owner.getByTestId("renewal-banner");
    await expect(banner).toContainText("تنتهي التجربة المجانية");
    await owner.getByTestId("renewal-link").click();
    // with the way back to the dashboard (the navigation rule's ?return=, AppShell since T005 Task 10b)
    await expect(owner).toHaveURL(new RegExp(`/${companyId}/settings/subscription\\?return=%2F${companyId}$`));
    await expect(owner.getByTestId("subscription-state")).toHaveText("تجربة مجانية");
    await expect(owner.getByTestId("subscription-reference")).toHaveText(/^MZ-[0-9A-F]{8}$/);

    await owner.getByRole("radio", { name: "دكان" }).check();
    await owner.getByRole("radio", { name: "شهر" }).check();
    await owner.getByLabel("فروع إضافية").fill("1");
    await expect(owner.getByTestId("subscription-total")).toContainText("17.00");
    await expect(owner.getByText("1234567", { exact: true })).toBeVisible(); // whole: the days under the dashboard's chart (the page before, kept hidden) read «1234567…» too
    await owner.getByLabel("رقم العملية").fill("TX-E2E-1");
    await owner.getByLabel("صورة إشعار التحويل").setInputFiles({ name: "receipt.png", mimeType: "image/png", buffer: PNG });
    await expect(owner.getByTestId("receipt-status")).toHaveText("رُفعت الصورة", { timeout: 20_000 });
    await owner.getByRole("button", { name: "أرسل طلب الاشتراك" }).click();
    await expect(owner.getByTestId("pending-request")).toContainText("قيد المراجعة", { timeout: 20_000 });
    await expect(owner.getByRole("link", { name: "أبلغ ميزان عبر واتساب" })).toHaveAttribute("href", /^https:\/\/wa\.me\/249912345678\?/);
    const number = (await sql<{ number: string }>("select number from public.subscription_requests where company_id = $1", [companyId]))[0].number;

    // ------------------------------------------------------------ the platform approves it in /admin
    await admin.goto("/admin"); // the overview counts what waits, and leads to it
    await expect(admin.getByTestId("pending-count")).not.toHaveText("0");
    await admin.getByRole("link", { name: "كل الطلبات" }).click();
    await expect(admin).toHaveURL(/\/admin\?tab=requests$/);
    const card = admin.getByTestId(`request-${number}`);
    await expect(card).toContainText("TX-E2E-1");
    await expect(card.getByRole("button", { name: "افتح الصورة" })).toBeVisible();
    await card.getByRole("button", { name: "اعتمد وفعّل" }).click();
    await admin.getByRole("dialog").getByRole("button", { name: "اعتمد وفعّل" }).click();
    await expect(admin.getByText(`اعتُمد الطلب ${number}`)).toBeVisible({ timeout: 20_000 });

    // ------------------------------------------------------------ the owner: active, no banner, the receipt
    await owner.goto(`/${companyId}`);
    await expect(owner.getByTestId("renewal-banner")).toHaveCount(0);
    await owner.goto(`/${companyId}/settings/subscription`);
    await expect(owner.getByTestId("subscription-state")).toHaveText("نشط");
    const row = owner.getByTestId(`request-${number}`);
    await expect(row).toContainText("مقبول");
    await row.getByRole("link", { name: "إيصال الاشتراك" }).click();
    await expect(owner.getByTestId("receipt-number")).toHaveText(/^SUBR-\d{6}$/);
    await expect(owner.getByText("TX-E2E-1")).toBeVisible();
    const receiptUrl = owner.url();

    // fix round 1 (spec 3): the receipt printed from a phone (Pixel 7 emulated, the pos-print pattern): only the document, one A4 page,
    // nothing wider than the screen, no navigation, no buttons
    const { viewport, userAgent, deviceScaleFactor, isMobile, hasTouch } = devices["Pixel 7"];
    const phoneCtx = await browser.newContext({ viewport, userAgent, deviceScaleFactor, isMobile, hasTouch, storageState: await owner.context().storageState() });
    const phone = await phoneCtx.newPage();
    await phone.goto(receiptUrl);
    await expect(phone.getByTestId("receipt-number")).toHaveText(/^SUBR-\d{6}$/);
    expect(await phone.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1)).toBe(true);
    await phone.emulateMedia({ media: "print" });
    await expect(phone.getByTestId("receipt-number")).toBeVisible();
    await expect(phone.getByRole("button", { name: "اطبع الإيصال" })).toBeHidden();
    await expect(phone.locator(".mz-side")).toBeHidden();
    await expect(phone.getByText("TX-E2E-1")).toBeVisible();
    const pdf = await phone.pdf({ format: "A4" });
    expect((pdf.toString("latin1").match(/\/Type\s*\/Page[^s]/g) ?? []).length).toBe(1);
    await phoneCtx.close();

    // the new limit (1 + 1 branch) is on the company
    expect((await sql<{ max_branches: number }>("select max_branches from public.companies where id = $1", [companyId]))[0].max_branches).toBe(2);

    // ------------------------------------------------------------ T005 Task 10c: a downgrade inside the paid period becomes a credit
    // The paid month starts at the trial end (3 days away), so its whole value converts (R = D): 17 - 12 = 5.00 of credit, nothing to pay.
    await owner.goto(`/${companyId}/settings/subscription`);
    await owner.getByLabel("فروع إضافية").fill("0");
    await expect(owner.getByText("قيمة المتبقي من اشتراكك الحالي")).toBeVisible();
    await expect(owner.getByTestId("credit-earned")).toContainText("5.00");
    await expect(owner.getByTestId("subscription-total")).toContainText("0.00");
    await expect(owner.getByTestId("nothing-due")).toBeVisible();
    await expect(owner.getByLabel("رقم العملية")).toHaveCount(0);
    await owner.getByRole("button", { name: "أرسل طلب الاشتراك" }).click();
    await expect(owner.getByTestId("pending-request")).toContainText("قيد المراجعة", { timeout: 20_000 });
    const down = (await sql<{ number: string }>("select number from public.subscription_requests where company_id = $1 and status = 'pending'", [companyId]))[0].number;
    await admin.goto("/admin?tab=requests");
    const downCard = admin.getByTestId(`request-${down}`);
    await expect(downCard).toContainText("لا تحويل");
    await downCard.getByRole("button", { name: "اعتمد وفعّل" }).click();
    await admin.getByRole("dialog").getByRole("button", { name: "اعتمد وفعّل" }).click();
    await expect(admin.getByText(`اعتُمد الطلب ${down}`)).toBeVisible({ timeout: 20_000 });
    await admin.goto("/admin?tab=credits");
    await expect(admin.getByRole("heading", { name: "أرصدة الشركات" })).toBeVisible();
    await expect(admin.getByText("بقالة الاشتراك").first()).toBeVisible();

    // the lower limit applies now; the credit is on the page and pays part of the renewal: 12 - 5 = 7.00
    expect((await sql<{ max_branches: number }>("select max_branches from public.companies where id = $1", [companyId]))[0].max_branches).toBe(1);
    await owner.goto(`/${companyId}/settings/subscription`);
    await expect(owner.getByTestId("credit-balance")).toContainText("5.00");
    await expect(owner.getByTestId("subscription-total")).toContainText("7.00");
    await owner.getByLabel("رقم العملية").fill("TX-E2E-2");
    await owner.getByLabel("صورة إشعار التحويل").setInputFiles({ name: "receipt.png", mimeType: "image/png", buffer: PNG });
    await expect(owner.getByTestId("receipt-status")).toHaveText("رُفعت الصورة", { timeout: 20_000 });
    await owner.getByRole("button", { name: "أرسل طلب الاشتراك" }).click();
    await expect(owner.getByTestId("pending-request")).toContainText("قيد المراجعة", { timeout: 20_000 });
    const renew = (await sql<{ number: string }>("select number from public.subscription_requests where company_id = $1 and status = 'pending'", [companyId]))[0].number;
    await admin.goto("/admin?tab=requests");
    const renewCard = admin.getByTestId(`request-${renew}`);
    await renewCard.getByRole("button", { name: "اعتمد وفعّل" }).click();
    await admin.getByRole("dialog").getByRole("button", { name: "اعتمد وفعّل" }).click();
    await expect(admin.getByText(`اعتُمد الطلب ${renew}`)).toBeVisible({ timeout: 20_000 });
    // the receipt shows the credit used
    await owner.goto(`/${companyId}/settings/subscription`);
    await owner.getByTestId(`request-${renew}`).getByRole("link", { name: "إيصال الاشتراك" }).click();
    await expect(owner.getByTestId("receipt-credit-used")).toContainText("5.00");
    expect((await sql<{ balance: string }>("select coalesce(sum(amount), 0)::numeric(20,2)::text as balance from public.company_credit_movements where company_id = $1",
      [companyId]))[0].balance).toBe("0.00");

    // ------------------------------------------------------------ the companies tab: found by a part of its name, extended, then suspended
    await admin.goto("/admin?tab=companies");
    await admin.getByLabel("ابحث باسم الشركة").fill("لا شركة بهذا الاسم");
    await admin.getByRole("button", { name: "ابحث", exact: true }).click();
    await expect(admin.getByText("لا شركة تطابق البحث أو الحالة المختارة.")).toBeVisible();
    // one of its own name: this stack keeps the companies of earlier runs
    const name = `بقالة ${companyId.slice(0, 8)}`;
    await sql("update public.companies set name = $2 where id = $1", [companyId, name]);
    await admin.goto("/admin?tab=companies");
    await admin.getByLabel("ابحث باسم الشركة").fill(companyId.slice(0, 8));
    await admin.getByRole("button", { name: "ابحث", exact: true }).click();
    const line = admin.getByTestId("admin-company");
    await expect(line).toHaveCount(1);
    await expect(line).toContainText("نشط");
    const endOf = async () => (await sql<{ ends: string }>("select subscription_ends_at::text as ends from public.companies where id = $1", [companyId]))[0].ends;
    const before = await endOf();
    await line.getByRole("button", { name: `مدّد: ${name}` }).click();
    const extend = admin.getByRole("dialog", { name: `مدّد: ${name}` });
    await extend.getByLabel("عدد الأشهر").fill("2");
    const said = (await extend.getByText(/تنتهي بعد التمديد في/).innerText()).match(/\d{2}\/\d{2}\/\d{4}/)![0];
    await extend.getByRole("button", { name: "مدّد", exact: true }).click();
    await expect(extend).toBeHidden({ timeout: 20_000 });
    await expect(line).toContainText(said, { timeout: 20_000 }); // the end the dialog said is the end the server gave
    expect(await endOf()).not.toBe(before);
    await line.getByRole("button", { name: `إجراءات أخرى: ${name}` }).click();
    await admin.getByRole("button", { name: "أوقف الشركة" }).click();
    const stop = admin.getByRole("dialog", { name: `أوقف الشركة: ${name}` });
    await expect(stop.getByRole("button", { name: "أوقف الشركة" })).toBeDisabled(); // not without a reason
    await stop.getByLabel("سبب الإيقاف").fill("تجربة");
    await stop.getByRole("button", { name: "أوقف الشركة" }).click();
    await expect(line).toContainText("موقوف", { timeout: 20_000 });
    expect((await sql<{ status: string }>("select status from public.companies where id = $1", [companyId]))[0].status).toBe("suspended");
  });
});
