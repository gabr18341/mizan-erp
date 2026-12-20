import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { Client } from "pg";
import { dbSkipReason, probeSupabase } from "./support";
import { challengeOnPage, enrollOnPage, freshCode } from "./two-step";

// T005 Task 13b: two-step verification, the user's whole chain (common.md «سلسلة المستخدم»), against the local stack (TOTP enroll/verify
// on in supabase/config.toml). A platform admin opens /admin, is sent to the setup (QR + key), confirms a code and lands on /admin; signed
// in again, the challenge comes before /admin. A company member turns it on from the side menu's «التحقق بخطوتين», the next sign-in asks
// for the code before the dashboard, and turning it off takes a fresh code. Codes are computed in the test from the key the page shows
// (e2e/two-step.ts). CI only (LOCAL_DB_URL makes the platform admin row). NOT run locally by the implementer.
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
  if (!skipReason && !process.env.LOCAL_DB_URL) skipReason = "LOCAL_DB_URL is not set (the platform admin fixture needs the local stack)";
});

async function sql(text: string, values: unknown[] = []) {
  const db = new Client({ connectionString: process.env.LOCAL_DB_URL });
  await db.connect();
  try {
    await db.query(text, values);
  } finally {
    await db.end();
  }
}

async function signUp(browser: Browser, email: string): Promise<Page> {
  const page = await (await browser.newContext()).newPage();
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  return page;
}

/** A new browser context signed in with the password (aal1), heading for `next`. */
async function signIn(browser: Browser, email: string, next = "/"): Promise<Page> {
  const page = await (await browser.newContext()).newPage();
  await page.goto(next === "/" ? "/login" : `/login?next=${encodeURIComponent(next)}`);
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "ادخل", exact: true }).click();
  return page;
}

test.describe("two-step verification (database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("a platform admin must set up two-step before /admin opens, and answers the code at every sign-in", async ({ browser }) => {
    test.setTimeout(180_000);
    const email = testEmail("mfa-admin");
    const page = await signUp(browser, email);
    await sql("insert into public.platform_admins (user_id) select id from auth.users where email = $1", [email]);

    // password only: /admin sends him to the setup, which says why
    await page.goto("/admin");
    await expect(page).toHaveURL(/\/two-step\?next=%2Fadmin$/, { timeout: 20_000 });
    await expect(page.getByText("التحقق بخطوتين إلزامي قبل فتح لوحة الإدارة")).toBeVisible();
    // a wrong code is said in the field and nothing opens
    await page.getByRole("button", { name: "ابدأ الإعداد" }).click();
    const secret = (await page.getByTestId("totp-secret").textContent({ timeout: 20_000 }))?.trim() ?? "";
    await page.getByLabel("الرمز المكوّن من ستة أرقام").fill("000000");
    await page.getByRole("button", { name: "تحقّق", exact: true }).click();
    await expect(page.getByText("الرمز غير صحيح أو انتهى وقته")).toBeVisible({ timeout: 20_000 });
    await page.getByLabel("الرمز المكوّن من ستة أرقام").fill(await freshCode(secret));
    await page.getByRole("button", { name: "تحقّق", exact: true }).click();
    await expect(page).toHaveURL(/\/admin$/, { timeout: 20_000 });
    await expect(page.getByRole("heading", { name: "الشركات والاشتراكات" })).toBeVisible();

    // a new sign-in (another device): the code comes before /admin
    const again = await signIn(browser, email, "/admin");
    await expect(again).toHaveURL(/\/two-step\?next=%2Fadmin$/, { timeout: 20_000 });
    await challengeOnPage(again, secret);
    await expect(again).toHaveURL(/\/admin$/, { timeout: 20_000 });
    await expect(again.getByRole("heading", { name: "الشركات والاشتراكات" })).toBeVisible();
  });

  test("a member turns two-step on from the side menu; the next sign-in asks for the code; turning it off takes a fresh code", async ({ browser }) => {
    test.setTimeout(240_000);
    const email = testEmail("mfa-member");
    const page = await signUp(browser, email);
    await page.getByLabel("اسم الشركة").fill("بقالة الخطوتين");
    await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
    await page.getByRole("button", { name: "التالي" }).click();
    await page.getByRole("button", { name: "أنشئ الشركة" }).click();
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const home = new URL(page.url()).pathname;

    // from the Settings hub's card (an owner has the hub; no button in the menu's foot any more)
    await page.goto(`${home}/settings`);
    await page.getByRole("link", { name: /التحقق بخطوتين/ }).click();
    await expect(page).toHaveURL(/\/settings\/two-step$/);
    await expect(page.getByTestId("two-step-status")).toHaveText("غير مفعّل", { timeout: 20_000 });
    await expect(page.getByText("يُطلب الرمز عند تسجيل الدخول والإنترنت متصل فقط")).toBeVisible();
    await page.getByRole("button", { name: "فعّل التحقق بخطوتين" }).click();
    const secret = await enrollOnPage(page);
    await expect(page.getByTestId("two-step-status")).toHaveText("مفعّل", { timeout: 20_000 });

    // a new sign-in: the code before the dashboard
    const again = await signIn(browser, email);
    await expect(again).toHaveURL(/\/two-step(\?next=.*)?$/, { timeout: 20_000 });
    await challengeOnPage(again, secret);
    await expect(again).not.toHaveURL(/\/two-step/, { timeout: 20_000 });
    await again.goto(home);
    await expect(again.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });

    // turning it off: a wrong code changes nothing, a fresh one does
    await again.goto(`${home}/settings`);
    await again.getByRole("link", { name: /التحقق بخطوتين/ }).click();
    await again.getByRole("button", { name: "أوقف التحقق بخطوتين" }).click();
    const off = again.getByTestId("two-step-disable");
    await off.getByLabel("الرمز المكوّن من ستة أرقام").fill("000000");
    await off.getByRole("button", { name: "أوقف التحقق بخطوتين" }).click();
    await expect(again.getByText("الرمز غير صحيح أو انتهى وقته")).toBeVisible({ timeout: 20_000 });
    await expect(again.getByTestId("two-step-status")).toHaveText("مفعّل");
    await off.getByLabel("الرمز المكوّن من ستة أرقام").fill(await freshCode(secret));
    await off.getByRole("button", { name: "أوقف التحقق بخطوتين" }).click();
    await expect(again.getByTestId("two-step-status")).toHaveText("غير مفعّل", { timeout: 20_000 });

    // and the next sign-in goes straight in, to the dashboard as before (T005 Task 14: a member's landing is unchanged)
    const third = await signIn(browser, email);
    await expect(third).not.toHaveURL(/\/login|\/two-step/, { timeout: 20_000 });
    await expect(third).toHaveURL(new RegExp(`${home}$`), { timeout: 20_000 });
  });

  // T005 Task 14 (owner 2026-12-17): a platform admin who signs in with no `next` lands on the platform panel, not on the merchant
  // system, even when he is also a member of a company; the company stays one tap away from /admin.
  test("a platform admin signs in and lands on /admin (through the two-step), with a link to his company", async ({ browser }) => {
    test.setTimeout(180_000);
    const email = testEmail("admin-landing");
    const page = await signUp(browser, email);
    await page.getByLabel("اسم الشركة").fill("شركة مدير المنصة");
    await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
    await page.getByRole("button", { name: "التالي" }).click();
    await page.getByRole("button", { name: "أنشئ الشركة" }).click();
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const home = new URL(page.url()).pathname;
    await sql("insert into public.platform_admins (user_id) select id from auth.users where email = $1", [email]);

    // first sign-in, no authenticator yet: straight to the setup for /admin, never the dashboard
    const first = await signIn(browser, email);
    await expect(first).toHaveURL(/\/two-step\?next=%2Fadmin$/, { timeout: 20_000 });
    const secret = await enrollOnPage(first);
    await expect(first).toHaveURL(/\/admin$/, { timeout: 20_000 });
    await expect(first.getByRole("heading", { name: "الشركات والاشتراكات" })).toBeVisible();
    // the merchant system: a visible link, not a typed address
    await first.getByRole("navigation", { name: "نظام شركتك" }).getByRole("link", { name: "شركة مدير المنصة" }).click();
    await expect(first).toHaveURL(new RegExp(`${home}$`), { timeout: 20_000 });

    // next sign-in: the code, then /admin
    const again = await signIn(browser, email);
    await expect(again).toHaveURL(/\/two-step/, { timeout: 20_000 });
    await challengeOnPage(again, secret);
    await expect(again).toHaveURL(/\/admin$/, { timeout: 20_000 });

    // an explicit destination still wins
    const explicit = await signIn(browser, email, home);
    await challengeOnPage(explicit, secret);
    await expect(explicit).toHaveURL(new RegExp(`${home}$`), { timeout: 20_000 });
  });
});
