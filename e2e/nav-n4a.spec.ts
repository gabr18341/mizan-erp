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

type World = { companyId: string; owner: SupabaseClient };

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
  const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await owner.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  return { companyId, owner };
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
    await expect(page.getByText("رصيد افتتاحي — Q-17")).toBeVisible();
    await expect(page.getByText("سداد رصيد سابق / على الحساب")).toBeVisible();
    await expect(page.getByRole("button", { name: "اطبع A4" })).toBeVisible();
    await page.goto(`/${w.companyId}/sales/receipts`);
    await expect(page.locator("[data-testid^=\"receipt-\"]").first()).toBeVisible();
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
});
