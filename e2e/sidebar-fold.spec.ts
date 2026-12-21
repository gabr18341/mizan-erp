import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { dbSkipReason, probeSupabase } from "./support";

// feat/sidebar-collapse: on a desktop the side menu folds to a strip of its icons (the button at its head, or Ctrl+B) and back; the
// choice is kept in a cookie, so the next page opens the same way. The phone keeps its drawer and has no fold button.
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

async function company(page: Page): Promise<string> {
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(testEmail("fold"));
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

test("the desktop menu folds to its icons and back, and the next page opens as it was left; the phone has no fold button", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  await page.setViewportSize({ width: 1440, height: 900 });
  const companyId = await company(page);
  const side = page.getByRole("complementary", { name: "القائمة" });
  const width = async () => (await side.boundingBox())!.width;
  expect(await width()).toBeGreaterThan(200);

  // fold: the strip keeps the areas' links (named for a screen reader), hides the company and branch, and says it is folded
  await clickHydrated(page.getByRole("button", { name: "اطوِ القائمة" }));
  const unfold = page.getByRole("button", { name: "وسّع القائمة" });
  await expect(unfold).toHaveAttribute("aria-expanded", "false");
  await expect.poll(width).toBeLessThan(80);
  await expect(page.getByLabel("الفرع")).toBeHidden();
  const home = side.getByRole("link", { name: "الرئيسية" });
  await expect(home).toBeVisible();
  // its name shows beside the icon on hover
  await home.hover();
  await expect(page.locator(".mz-sidebar__tip")).toHaveText("الرئيسية");

  // the next page opens folded (the server reads the cookie: no open-then-fold jump)
  await page.goto(`/${companyId}/sales`);
  await expect(page.getByRole("button", { name: "وسّع القائمة" })).toBeVisible();
  expect(await width()).toBeLessThan(80);

  // Ctrl+B unfolds it
  await page.locator("main").click({ position: { x: 5, y: 5 } });
  await page.keyboard.press("Control+b");
  await expect(page.getByRole("button", { name: "اطوِ القائمة" })).toHaveAttribute("aria-expanded", "true");
  await expect.poll(width).toBeGreaterThan(200);

  // the phone: the drawer as before, no fold button
  await page.setViewportSize({ width: 375, height: 812 });
  await expect(page.getByRole("button", { name: "اطوِ القائمة" })).toBeHidden();
  await page.getByRole("button", { name: "افتح القائمة" }).click();
  await expect(side.getByRole("link", { name: "الرئيسية" })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
});
