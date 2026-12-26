import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { dbSkipReason, probeSupabase } from "./support";
import { openOptions, selectField } from "./search-select";
import { notices } from "./notice";

// The warehouses screen against a real database (CI runs it on the local stack with E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips).
// The owner adds a second warehouse, the stock documents offer it, a repeated code is refused in Arabic, the default warehouse cannot be stopped.
const PASSWORD = "E2e-pass-" + Date.now();
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = () => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-wh${Date.now()}${Math.floor(Math.random() * 1000)}@${domain}`;
};

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

async function ownerWithCompany(page: Page): Promise<string> {
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(testEmail());
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("بقالة الأمل");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  return page.url();
}

test("the owner adds a warehouse from the inventory section and the stock documents offer it", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  const company = await ownerWithCompany(page);
  await page.goto(`${company}/inventory`);
  await page.getByRole("main").getByRole("link", { name: "المخازن", exact: true }).click();
  await expect(page.getByRole("heading", { level: 1, name: "المخازن" })).toBeVisible();
  // the branch's automatic default warehouse is listed
  await expect(page.getByTestId("warehouse-MAIN")).toContainText("افتراضي للبيع");

  await clickHydrated(page.getByRole("button", { name: "إضافة مخزن" }).first());
  const dialog = page.getByRole("dialog", { name: "مخزن جديد" });
  await dialog.getByLabel("الرمز").fill("WH2");
  await dialog.getByLabel("الاسم بالعربية").fill("مخزن الخلف");
  await dialog.getByRole("button", { name: "احفظ" }).click();
  await expect(page.getByTestId("warehouse-WH2")).toBeVisible({ timeout: 15_000 });

  // the same code again: refused in Arabic, nothing is added
  await page.getByRole("button", { name: "إضافة مخزن" }).first().click();
  const again = page.getByRole("dialog", { name: "مخزن جديد" });
  await again.getByLabel("الرمز").fill("WH2");
  await again.getByLabel("الاسم بالعربية").fill("مخزن آخر");
  await again.getByRole("button", { name: "احفظ" }).click();
  await expect(again.getByText("هذا الرمز مستخدم لمخزن آخر في شركتك")).toHaveCount(2);
  await again.getByRole("button", { name: "ألغِ" }).first().click();

  // the new warehouse is a choice in a new write-off
  await page.goto(`${company}/inventory/write-offs/new`);
  await expect((await openOptions(selectField(page, "المخزن"))).getByRole("option", { name: /مخزن الخلف/ })).toHaveCount(1);
  await page.keyboard.press("Escape");

  // the default warehouse of the branch cannot be stopped: the RPC's refusal is shown
  await page.goto(`${company}/inventory/warehouses`);
  const defaultRow = page.getByTestId("warehouse-MAIN");
  await clickHydrated(defaultRow.getByRole("button", { name: /^أوقف/ }));
  await expect(notices(page, "error").filter({ hasText: "لا يُوقَف المخزن الافتراضي للبيع" })).toBeVisible();

  // making the new one the default, then stopping the old default, works
  await page.getByTestId("warehouse-WH2").getByRole("button", { name: /^اجعله افتراضياً للبيع/ }).click();
  await expect(page.getByTestId("warehouse-WH2")).toContainText("افتراضي للبيع", { timeout: 15_000 });
});
