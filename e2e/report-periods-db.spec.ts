import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// Owner's test, 27 Dec: two dates typed in the page (the fields send day/month/year) reach the report's RPC. The printed head's days are the ones the RPC
// answers with, so they are what it was asked for. The requests themselves are asserted in src/lib/print/__tests__/report-periods.test.tsx.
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
  const email = testEmail("periods-owner");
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

// a period before the company existed: no default could show these days
const FROM = "01/01/2020", TO = "15/03/2020", ISO = /from=2020-01-01&to=2020-03-15/;

async function periodIsApplied(page: Page, url: string, exported: boolean) {
  await page.goto(url);
  const from = page.locator("input[name=from]:visible"), to = page.locator("input[name=to]:visible");
  const paper = page.locator("main .mz-pd-report");
  const apply = async (a: string, b: string) => {
    for (const [field, day] of [[from, a], [to, b]] as const) {
      await field.fill("");
      await field.pressSequentially(day.replaceAll("/", ""));
      await expect(field).toHaveValue(day);
    }
    await page.locator("form:has(input[name=from]:visible) button[type=submit]").click();
    await expect(page).toHaveURL(new RegExp(`from=${encodeURIComponent(a)}&to=${encodeURIComponent(b)}`));
    await expect(from).toHaveValue(a);
    await expect(to).toHaveValue(b);
  };
  await expect(paper).toHaveCount(1);
  await expect(paper).not.toContainText(FROM);

  await apply(FROM, TO);
  await expect(paper).toContainText(FROM);
  await expect(paper).toContainText(TO);
  if (exported) await expect(page.locator("main a[href*='/export/']")).toHaveAttribute("href", ISO);
  await expect(page.getByText(/قيمة غير صالحة|تاريخ البداية بعد/)).toHaveCount(0);

  // not a date: said at the field, and no figures, paper or file for another period
  await apply("31/02/2020", TO);
  await expect(page.getByText(/قيمة غير صالحة/)).toBeVisible();
  await expect(paper).toHaveCount(0);
  await expect(page.locator("main a[href*='/export/']")).toHaveCount(0);
}

test.describe("a period typed in the page", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("sales reports", async ({ page }) => {
    const w = await world(page);
    await periodIsApplied(page, `/${w.companyId}/sales/reports`, true);
  });

  test("purchase reports", async ({ page }) => {
    const w = await world(page);
    await periodIsApplied(page, `/${w.companyId}/purchases/reports`, false);
  });

  test("HR reports: payroll and attendance", async ({ page }) => {
    const w = await world(page);
    for (const tab of ["payroll", "attendance"]) await periodIsApplied(page, `/${w.companyId}/hr/reports?tab=${tab}`, false);
  });

  test("a customer's statement", async ({ page }) => {
    const w = await world(page);
    const c = must(await w.owner.rpc("customer_upsert", { p_company_id: w.companyId, p_customer: { name: "عميل الفترة", currency: "SDG" } }), "customer") as { id: string };
    await periodIsApplied(page, `/${w.companyId}/sales/customers/${c.id}/statement`, true);
  });

  test("a supplier's statement", async ({ page }) => {
    const w = await world(page);
    const s = must(await w.owner.rpc("supplier_upsert", { p_company_id: w.companyId, p_supplier: { name: "مورد الفترة" } }), "supplier") as { id: string };
    await periodIsApplied(page, `/${w.companyId}/purchases/suppliers/${s.id}/statement`, true);
  });
});
