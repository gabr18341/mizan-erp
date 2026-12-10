import { expect, test } from "@playwright/test";
import type { Browser, BrowserContext, Page } from "@playwright/test";
import { dbSkipReason, probeSupabase } from "./support";

// The way into the till (nav round N2), against a real database (CI: local stack). NOT RUN in the implementer's environment (no
// Supabase stack): every locator was read against the components' accessible names.
// A cashier opens «نقطة البيع» from the menu on the shop's device and registers it; the owner approves it from «أجهزة البيع»; the
// cashier refreshes and opens the till, which knows the device (its lock screen shows).
const PASSWORD = "E2e-pass-" + Date.now();
const CASHIER_PIN = "1357";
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

/** An owner with a fresh company (onboarding: one branch «الفرع الرئيسي»); returns its id. */
async function owner(page: Page): Promise<string> {
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(testEmail("pos-entry-owner"));
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("بقالة النيل");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  return page.url().split("/").pop()!;
}

/** The owner invites a cashier of the main branch; the cashier accepts in a context of its own and sets their POS PIN. */
async function cashier(ownerPage: Page, browser: Browser, companyId: string): Promise<{ context: BrowserContext; page: Page }> {
  const email = testEmail("pos-entry-cashier");
  await ownerPage.goto(`/${companyId}/settings/members`);
  await ownerPage.getByLabel("البريد الإلكتروني").fill(email);
  await ownerPage.getByLabel("الدور").selectOption("cashier");
  await ownerPage.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await ownerPage.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await ownerPage.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const context = await browser.newContext();
  const page = await context.newPage();
  await page.goto(link);
  await page.getByRole("link", { name: "أنشئ حساباً" }).click();
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.getByRole("button", { name: "اقبل الدعوة" }).click();
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return { context, page };
}

test.describe("the way into the till (nav round N2)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("a cashier registers the device, the owner approves it from «أجهزة البيع», the cashier opens the till", async ({ page, browser }) => {
    const companyId = await owner(page);
    // before any device: the terminals page explains the two steps (and the owner, a POS member, may register his own device)
    await page.goto(`/${companyId}/settings/terminals`);
    await expect(page.getByText("1. على جهاز المحل", { exact: false })).toBeVisible();
    await expect(page.getByRole("link", { name: "سجّل هذا الجهاز كنقطة بيع" })).toHaveAttribute("href", `/${companyId}/pos`);

    const { context, page: till } = await cashier(page, browser, companyId);
    // the cashier's home offers the till; the side menu has its own entry
    // exact: «رمز نقطة البيع الخاص بي» also contains the words
    await expect(till.getByRole("link", { name: "نقطة البيع", exact: true }).first()).toBeVisible();
    await till.goto(`/${companyId}/pos`);
    await expect(till.getByRole("heading", { name: "سجّل هذا الجهاز" })).toBeVisible({ timeout: 20_000 });
    // the PIN hint leads to the POS PIN page and back here
    await expect(till.getByRole("link", { name: "عيّن رمز نقطة البيع" })).toHaveAttribute("href", `/${companyId}/settings/pos-pin?return=${encodeURIComponent(`/${companyId}/pos`)}`);
    await till.getByRole("link", { name: "عيّن رمز نقطة البيع" }).click();
    await till.getByLabel("الرمز الجديد", { exact: true }).fill(CASHIER_PIN);
    await till.getByLabel("أعد كتابة الرمز الجديد", { exact: true }).fill(CASHIER_PIN);
    await till.getByRole("button", { name: "احفظ الرمز" }).click();
    await till.getByRole("link", { name: "ارجع إلى حيث كنت" }).click();
    await expect(till).toHaveURL(new RegExp(`/${companyId}/pos$`));

    // one branch: it is chosen already; the name is optional
    await till.getByLabel("اسم الجهاز (اختياري)").fill("الكاشير 1");
    await till.getByRole("button", { name: "سجّل هذا الجهاز" }).click();
    // the answer itself shows the waiting state (round 1, I-2): the form is gone, so it cannot be sent twice
    await expect(till.getByRole("heading", { name: "بانتظار اعتماد الجهاز" })).toBeVisible({ timeout: 15_000 });
    await expect(till.getByRole("button", { name: "سجّل هذا الجهاز" })).toHaveCount(0);
    // a cashier cannot approve: no approve button, only refresh
    await expect(till.getByRole("button", { name: "اعتمد الجهاز" })).toHaveCount(0);

    // the owner approves it
    await page.goto(`/${companyId}/settings/terminals`);
    const row = page.getByRole("row", { name: /الكاشير 1/ });
    await expect(row.getByText("ينتظر الاعتماد")).toBeVisible();
    await row.getByRole("button", { name: "اعتمد" }).click();
    await expect(row.getByText("معتمد", { exact: true })).toBeVisible({ timeout: 15_000 });
    // a terminal belongs to one device: the owner's browser is not it, so it is not offered here, and there is no link to copy
    await expect(row.getByRole("button", { name: "افتح على هذا الجهاز" })).toHaveCount(0);
    await expect(row.getByRole("button", { name: "انسخ الرابط" })).toHaveCount(0);
    await expect(row.getByText(/يعمل على جهازه «الكاشير 1»/)).toBeVisible();

    // the cashier refreshes and opens the till: the till knows this device (no «unknown device»)
    await till.getByRole("button", { name: "حدّث" }).click();
    await expect(till.getByRole("heading", { name: "هذا الجهاز جاهز للبيع" })).toBeVisible({ timeout: 15_000 });
    await till.getByRole("button", { name: "افتح نقطة البيع" }).click();
    await expect(till).toHaveURL(new RegExp(`/pos/[0-9a-f-]{36}\\?company=${companyId}$`), { timeout: 20_000 });
    await expect(till.getByRole("heading", { name: "من يبيع على هذا الجهاز؟" })).toBeVisible({ timeout: 30_000 });
    await context.close();
  });

  test("the owner registers his own shop device and approves it on the same screen (nav N2 re-review NI-1)", async ({ page }) => {
    const companyId = await owner(page);
    await page.goto(`/${companyId}/pos`);
    await expect(page.getByRole("heading", { name: "سجّل هذا الجهاز" })).toBeVisible({ timeout: 20_000 });
    await page.getByRole("button", { name: "سجّل هذا الجهاز" }).click();
    await expect(page.getByRole("heading", { name: "بانتظار اعتماد الجهاز" })).toBeVisible({ timeout: 15_000 });
    // the register button's busy state does not carry over: «اعتمد الجهاز» is enabled at once, without a reload
    const approve = page.getByRole("button", { name: "اعتمد الجهاز" });
    await expect(approve).toBeEnabled();
    await approve.click();
    await expect(page.getByRole("heading", { name: "هذا الجهاز جاهز للبيع" })).toBeVisible({ timeout: 15_000 });
  });
});
