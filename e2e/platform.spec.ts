import { ESLint } from "eslint";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";

import { dbSkipReason, probeSupabase } from "./support";

// Flows that need Supabase (signup, onboarding, invites, RLS) skip themselves, with the reason named, when the instance
// behind NEXT_PUBLIC_SUPABASE_URL is unreachable or requires email confirmation (see e2e/support.ts: a hosted project
// with confirmation ON would be sent real emails). CI sets E2E_REQUIRE_SUPABASE=1 against the local stack, where
// neither is allowed to skip: the run fails instead of silently dropping the DB specs.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
// Hosted Supabase rejects reserved domains such as .test, so against a hosted project set E2E_EMAIL to a
// mailbox you own (plus-addressing is used: you@example.org → you+e2e-<tag><stamp>@example.org).
// The local CI stack accepts the default.
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

/** Signs up through the UI; with confirmation off the visitor lands straight on onboarding. */
async function signUp(page: Page, email: string) {
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
}

async function createCompany(page: Page, name = "بقالة الأمل", branch = "الفرع الرئيسي") {
  await page.getByLabel("اسم الشركة").fill(name);
  await page.getByLabel("اسم الفرع").fill(branch);
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
}

test.describe("direction, language and guards (no database needed)", () => {
  test("the whole page is dir=rtl in Arabic and flips with the English toggle", async ({ page }) => {
    await page.goto("/login");
    await expect(page.locator("html")).toHaveAttribute("dir", "rtl");
    await expect(page.locator("html")).toHaveAttribute("lang", "ar");
    await expect(page.getByRole("heading", { name: "سجّل دخولك" })).toBeVisible();
    await page.getByRole("button", { name: "English" }).click();
    await expect(page.getByRole("heading", { name: "Sign in" })).toBeVisible();
    await expect(page.locator("html")).toHaveAttribute("dir", "ltr");
    await page.getByRole("button", { name: "العربية" }).click();
    await expect(page.locator("html")).toHaveAttribute("dir", "rtl");
  });

  test("RTL snapshot: INV-KH-000123 · SDG 85,000 keeps its order and isolates LTR runs (Review Focus 5)", async ({ page }) => {
    await page.goto("/design");
    await expect(page.locator("html")).toHaveAttribute("dir", "rtl");
    const line = page.getByTestId("doc-line");
    const doc = line.locator("bdi").first();
    const amount = line.locator(".mz-amount");
    await expect(doc).toHaveText("INV-KH-000123");
    await expect(amount).toHaveText("SDG85,000");
    // Both runs are isolated left-to-right inside the right-to-left line.
    for (const el of [doc, amount]) {
      await expect(el).toHaveCSS("direction", "ltr");
      await expect(el).toHaveCSS("unicode-bidi", /isolate/);
    }
    // First logical item (the document number) sits to the right of the amount; inside the amount the
    // currency sits left of the number, i.e. it reads "SDG 85,000" and not "85,000 SDG".
    // toHaveText/toHaveCSS pass on a streamed boundary React has not revealed yet, where boundingBox() is null: wait until shown
    await expect(doc).toBeVisible();
    await expect(amount).toBeVisible();
    const [d, a] = await Promise.all([doc.boundingBox(), amount.boundingBox()]);
    expect(d!.x).toBeGreaterThan(a!.x);
    const cur = await amount.locator(".mz-amount__cur").boundingBox();
    expect(cur!.x).toBeLessThan(a!.x + a!.width / 2);
    // Fonts are self-hosted: no request ever goes to Google Fonts.
    const external: string[] = [];
    page.on("request", (r) => { if (/fonts\.(googleapis|gstatic)\.com/.test(r.url())) external.push(r.url()); });
    await page.reload();
    expect(external).toEqual([]);
  });

  test("login page: labelled fields, 44px touch targets, visible focus", async ({ page }) => {
    await page.goto("/login");
    await expect(page.getByRole("button", { name: "ادخل" })).toBeVisible(); // the form streams in behind Suspense
    for (const label of ["البريد الإلكتروني", "كلمة المرور"]) {
      const box = await page.getByLabel(label).boundingBox();
      expect(box!.height).toBeGreaterThanOrEqual(44);
    }
    for (const btn of [page.getByRole("button", { name: "ادخل" })]) {
      expect((await btn.boundingBox())!.height).toBeGreaterThanOrEqual(44);
    }
    await page.getByLabel("البريد الإلكتروني").focus();
    const shadow = await page.getByLabel("البريد الإلكتروني").evaluate((el) => getComputedStyle(el).boxShadow);
    expect(shadow).not.toBe("none");
  });

  test("mobile (390px): tables scroll inside their wrapper, the page itself does not overflow", async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    for (const path of ["/design/members", "/design/dashboard"]) {
      await page.goto(path);
      const widths = await page.evaluate(() => ({ scroll: document.documentElement.scrollWidth, inner: window.innerWidth }));
      expect(widths.scroll).toBeLessThanOrEqual(widths.inner);
    }
  });

  test("jsx-a11y reports nothing on the app sources", async () => {
    const eslint = new ESLint({ cwd: process.cwd() });
    const results = await eslint.lintFiles(["src/**/*.tsx"]);
    const a11y = results.flatMap((r) => r.messages.filter((m) => m.ruleId?.startsWith("jsx-a11y/")));
    expect(a11y).toEqual([]);
  });

  test("signed-out visitors are sent to /login, whatever company id they try", async ({ page }) => {
    for (const path of ["/", "/onboarding", "/admin", "/00000000-0000-4000-8000-000000000000/settings/members"]) {
      await page.goto(path);
      await expect(page).toHaveURL(/\/login(\?next=.*)?$/);
      expect(new URL(page.url()).searchParams.get("next") ?? "/").toBe(path);
    }
  });
});

test.describe("platform flows (need the database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("signup, create company 'بقالة الأمل', land on /<companyId> and see 'صباح الخير'", async ({ page }) => {
    await signUp(page, testEmail("owner"));
    await createCompany(page);
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/);
    await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible();
  });

  test("double submit of 'إنشاء الشركة' creates exactly one company (Review Focus 4)", async ({ page }) => {
    await signUp(page, testEmail("dbl"));
    await page.getByLabel("اسم الشركة").fill("بقالة الأمل");
    await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
    await page.getByRole("button", { name: "التالي" }).click();
    // Two submissions before React can disable the button: the shared request id makes the RPC idempotent.
    const wizard = page.locator("form", { has: page.getByRole("button", { name: "أنشئ الشركة" }) });
    await wizard.evaluate((form: HTMLFormElement) => { form.requestSubmit(); form.requestSubmit(); });
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/);
    await expect(page.locator("#company-switcher option")).toHaveCount(1);
  });

  test("owner invites a main-branch-only cashier who accepts, sees no Settings link and only their branch", async ({ page, browser }) => {
    const ownerEmail = testEmail("own");
    const cashierEmail = testEmail("cash");
    await signUp(page, ownerEmail);
    await createCompany(page);
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/);
    const companyUrl = page.url();

    // A trial company allows three branches: create a second one, then invite the cashier to the main branch only.
    await page.goto(`${companyUrl}/settings/branches`);
    await page.getByLabel("الاسم بالعربية").fill("فرع الخرطوم");
    await page.getByLabel("الرمز").fill("KH");
    await page.getByRole("button", { name: "احفظ" }).click();
    await expect(page.getByText("حُفظ الفرع")).toBeVisible();

    await page.goto(`${companyUrl}/settings/members`);
    await page.getByLabel("البريد الإلكتروني").fill(cashierEmail);
    await page.getByLabel("الدور").selectOption("cashier");
    await page.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
    await page.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
    const link = await page.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();

    const cashierCtx = await browser.newContext();
    const cashier = await cashierCtx.newPage();
    await cashier.goto(link);
    await cashier.getByRole("link", { name: "أنشئ حساباً" }).click();
    await cashier.getByLabel("البريد الإلكتروني").fill(cashierEmail);
    await cashier.getByLabel("كلمة المرور").fill(PASSWORD);
    await cashier.getByRole("button", { name: "أنشئ الحساب" }).click();
    await cashier.getByRole("button", { name: "اقبل الدعوة" }).click();
    await expect(cashier.getByRole("heading", { name: "صباح الخير" })).toBeVisible();
    await expect(cashier.locator("#branch-switcher option")).toHaveText(["الفرع الرئيسي"]);
    await expect(cashier.locator("#branch-switcher option", { hasText: "فرع الخرطوم" })).toHaveCount(0);
    const cashierHome = new URL(cashier.url()).pathname;
    // No way into the company's settings: no «الإعدادات» link anywhere; the settings pages a cashier has are his own: the POS PIN (a
    // direct entry of the menu) and, since T005 Task 13b, «التحقق بخطوتين» (every member's own two-step, a direct entry too). Exactly these two
    // links lead under /settings (final fix wave: the T005 link made the old count of one wrong).
    const menu = cashier.getByRole("navigation", { name: "التنقل الرئيسي" });
    await expect(cashier.getByRole("link", { name: "الإعدادات", exact: true })).toHaveCount(0);
    await expect(menu.getByRole("link", { name: "رمز نقطة البيع الخاص بي", exact: true })).toHaveAttribute("href", new RegExp(`^${cashierHome}/settings/pos-pin(\\?|$)`));
    await expect(menu.getByRole("link", { name: "التحقق بخطوتين", exact: true })).toHaveAttribute("href", new RegExp(`^${cashierHome}/settings/two-step(\\?|$)`));
    const settingsPaths = await cashier.locator('a[href*="/settings"]').evaluateAll((as) => as.map((a) => new URL((a as HTMLAnchorElement).href).pathname).sort());
    expect(settingsPaths).toEqual([`${cashierHome}/settings/pos-pin`, `${cashierHome}/settings/two-step`]);
    // the PIN page itself: its back link leads Home, never to a Settings hub
    await menu.getByRole("link", { name: "رمز نقطة البيع الخاص بي", exact: true }).click();
    await expect(cashier.getByRole("heading", { name: "رمز نقطة البيع الخاص بي" })).toBeVisible();
    await expect(cashier.getByRole("link", { name: "رجوع إلى الرئيسية", exact: true })).toBeVisible();
    await expect(cashier.getByRole("link", { name: /الإعدادات/ })).toHaveCount(0);
    // opening the company's settings by address is refused, the hub included
    for (const path of ["settings", "settings/members", "settings/branches", "settings/terminals"]) {
      await cashier.goto(`${cashierHome}/${path}`);
      await expect(cashier.getByRole("heading", { name: "لا تملك صلاحية" })).toBeVisible();
      await expect(cashier.getByLabel("البريد الإلكتروني")).toHaveCount(0);
      await expect(cashier.getByText("فرع الخرطوم")).toHaveCount(0);
    }
    await cashierCtx.close();
  });

  test("a trial company is limited to three branches: the 4th is refused with a clear message", async ({ page }) => {
    await signUp(page, testEmail("lim"));
    await createCompany(page);
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/);
    const companyUrl = page.url();
    await page.goto(`${companyUrl}/settings/branches`);
    for (const [name, code] of [["فرع الخرطوم", "KH"], ["فرع أم درمان", "OM"]]) {
      await page.getByLabel("الاسم بالعربية").fill(name);
      await page.getByLabel("الرمز").fill(code);
      await page.getByRole("button", { name: "احفظ" }).click();
      await expect(page.getByText("حُفظ الفرع")).toBeVisible();
    }
    await page.getByLabel("الاسم بالعربية").fill("فرع بحري");
    await page.getByLabel("الرمز").fill("BH");
    await page.getByRole("button", { name: "احفظ" }).click();
    // the T005 Task 10b sentence: the plan's limit, and where to lift it (final fix wave: the old sentence was replaced then)
    await expect(page.getByRole("alert").filter({ hasText: "وصلت إلى حد الفروع في باقتك — أوقف فرعاً أو أضف فروعاً من «الاشتراك»" })).toBeVisible();
  });

  test("user A opening company B's id sees 'لا تملك صلاحية' and no data", async ({ page, browser }) => {
    await signUp(page, testEmail("a"));
    await createCompany(page, "شركة أ");
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/);
    const ctxB = await browser.newContext();
    const b = await ctxB.newPage();
    await signUp(b, testEmail("b"));
    await createCompany(b, "شركة ب");
    await expect(b).toHaveURL(/\/[0-9a-f-]{36}$/);
    const companyB = b.url();
    await page.goto(companyB);
    await expect(page.getByRole("heading", { name: "لا تملك صلاحية" })).toBeVisible();
    await expect(page.getByText("شركة ب")).toHaveCount(0);
    await ctxB.close();
  });
});
