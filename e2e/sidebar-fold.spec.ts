import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated, hydrated } from "./hydration";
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
  // the shell's own field, by its whole name: the onboarding form just left stays in the page, hidden (cacheComponents keeps the page before), and
  // its «اسم الفرع» holds this word too
  await expect(side.getByLabel("الفرع", { exact: true })).toBeHidden();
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

// the same menu over the design preview (no database): its cookie is read by the server there as the company shell reads it
test.describe("the folded menu and the dashboard's charts (preview, no database)", () => {
  const PREVIEW = "/design/owner-dashboard";
  const side = (page: Page) => page.getByRole("complementary", { name: "القائمة" });
  const width = async (page: Page) => (await side(page).boundingBox())!.width;

  test("folded, every icon keeps its name for a screen reader, the bell and the fold button stand together, and the next page opens folded", async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 900 });
    await page.goto(PREVIEW);
    await clickHydrated(page.getByRole("button", { name: "اطوِ القائمة" }));
    await expect.poll(() => width(page)).toBeLessThan(80);
    for (const name of ["الرئيسية", "المبيعات", "المخزون", "الحسابات", "الإعدادات"]) await expect(side(page).getByRole("link", { name, exact: true })).toBeVisible();
    for (const name of ["English", "اخرج"]) await expect(side(page).getByRole("button", { name, exact: true })).toBeVisible();
    await expect(side(page).getByRole("button", { name: /^التنبيهات/ })).toBeVisible();
    // the keyboard sees the name beside the icon too
    await side(page).getByRole("link", { name: "المبيعات", exact: true }).focus();
    await expect(page.locator(".mz-sidebar__tip")).toHaveText("المبيعات");
    await page.reload();
    await expect(page.getByRole("button", { name: "وسّع القائمة" })).toBeVisible();
    expect(await width(page)).toBeLessThan(80);
    expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
  });

  test("Ctrl+B folds it, on an Arabic keyboard too, and leaves a field being typed in alone", async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 900 });
    await page.goto(PREVIEW);
    await hydrated(page.getByRole("button", { name: "اطوِ القائمة" }));
    await page.keyboard.press("Control+b");
    await expect.poll(() => width(page)).toBeLessThan(80);
    await page.evaluate(() => document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "لا", code: "KeyB", ctrlKey: true, bubbles: true })));
    await expect.poll(() => width(page)).toBeGreaterThan(200);
    await page.evaluate(() => { const i = document.createElement("input"); document.querySelector("main")!.append(i); i.focus(); });
    await page.keyboard.press("Control+b");
    await page.waitForTimeout(300);
    expect(await width(page)).toBeGreaterThan(200);
  });

  test("the charts stand on a phone with no sideways scroll, carry their figures as tables, and a tap opens that day's report", async ({ page }) => {
    for (const q of ["", "?case=big", "?case=credit", "?case=loss"]) {
      await page.setViewportSize({ width: 375, height: 812 });
      await page.goto(`${PREVIEW}${q}`);
      await expect(page.locator(".recharts-surface")).toHaveCount(2, { timeout: 15_000 });
      expect(await page.evaluate(() => document.documentElement.scrollWidth), q).toBeLessThanOrEqual(375);
    }
    await page.goto(`${PREVIEW}?branch=11111111-1111-4111-8111-111111111111&period=7d`);
    const chart = page.getByTestId("chart-sales");
    await expect(chart.getByRole("table").locator("tbody tr")).toHaveCount(7);
    const surface = chart.getByRole("application", { name: "المبيعات يوماً بيوم مقارنة بالفترة السابقة" });
    await expect(surface).toBeVisible({ timeout: 15_000 });
    await surface.scrollIntoViewIfNeeded();
    const box = (await surface.boundingBox())!;
    await page.mouse.move(box.x + 30, box.y + box.height / 2);
    await page.mouse.move(box.x + 12, box.y + box.height / 2, { steps: 4 });
    await expect(page.locator(".mz-chart-tip")).toContainText("21 ديسمبر 2026");
    const opened = page.waitForRequest((r) => /\/sales\/reports\?/.test(r.url()));
    await page.mouse.click(box.x + 12, box.y + box.height / 2);
    expect((await opened).url()).toMatch(/\?group=day&from=2026-12-21&to=2026-12-21&branch=11111111-/);
  });

  test("the rest of the dashboard is there before the trends, and nothing moves when they come", async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 900 });
    await page.addInitScript(() => {
      const w = window as unknown as { __cls: number };
      w.__cls = 0;
      new PerformanceObserver((l) => { for (const e of l.getEntries() as unknown as { value: number }[]) w.__cls += e.value; }).observe({ type: "layout-shift", buffered: true });
    });
    await page.goto(`${PREVIEW}?case=late`, { waitUntil: "commit" });
    await expect(page.getByTestId("kpi-sales-today")).toContainText("742,000");
    await expect(page.getByTestId("dash-period-month")).toBeVisible();
    await expect(page.getByTestId("trend-sales")).toHaveCount(0);
    await expect(page.getByTestId("trend-sales")).toBeVisible({ timeout: 10_000 });
    await expect(page.locator(".recharts-surface")).toHaveCount(2, { timeout: 15_000 });
    expect(await page.evaluate(() => (window as unknown as { __cls: number }).__cls)).toBeLessThan(0.1);
  });
});
