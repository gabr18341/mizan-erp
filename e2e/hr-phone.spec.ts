import { mkdirSync } from "node:fs";
import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// HR on a phone (T005 Task 12; the pos-print lesson: every printable document is tested in phone emulation). The payslip an employee
// receives is printed from a 390 px screen: in print media the slip is there and the app's chrome is not, and Chrome's print pipeline
// (page.pdf) gives A4 pages. Screenshots of the HR screens at 390 px and 1280 px are kept under test-results/hr for review; none of them
// scrolls sideways. Written for CI; not run locally.
const DIR = process.env.PRINT_OUT_DIR ? `${process.env.PRINT_OUT_DIR}/hr` : "test-results/hr";
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const PHONE = { width: 390, height: 844 };
const DESKTOP = { width: 1280, height: 800 };

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
  mkdirSync(DIR, { recursive: true });
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

/** An owner whose company has two employees, an advance and an approved run of this month (fixtures through the RPCs). */
async function world(page: Page) {
  const [local, domain] = E2E_EMAIL.split("@");
  const email = `${local}+e2e-hrphone${stamp()}@${domain}`;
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
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  if ((await db.auth.signInWithPassword({ email, password: PASSWORD })).error) throw new Error("fixture sign-in");
  const branch = must(await db.from("branches").select("id").eq("company_id", companyId).single(), "branch") as { id: string };
  const box = must(await db.from("cash_accounts").select("id").eq("company_id", companyId).eq("currency", "SDG").limit(1).single(), "box") as { id: string };
  const tz = must(await db.from("companies").select("timezone").eq("id", companyId).single(), "company") as { timezone: string };
  const month = new Intl.DateTimeFormat("en-CA", { timeZone: tz.timezone }).format(new Date()).slice(0, 7);
  const emp = async (name: string, phone: string, basic: number) => {
    const e = must(await db.rpc("employee_upsert", { p_company_id: companyId, p_employee: { full_name: name, phone, branch_id: branch.id, hired_on: "2025-01-01" } }), "employee") as { id: string };
    must(await db.rpc("employee_salary_set", { p_company_id: companyId, p_employee_id: e.id, p_salary: { effective_from: "2025-01-01", basic } }), "salary");
    return e.id;
  };
  const e1 = await emp("خالد عثمان", "0912777888", 240000);
  const e2 = await emp("فاطمة الزين", "0912777999", 180000);
  const adv = must(await db.rpc("advance_create", { p_company_id: companyId, p_advance: {
    request_id: crypto.randomUUID(), employee_id: e1, amount: 24000, installments: 2, start_month: month, cash_account_id: box.id,
  } }), "advance") as { id: string };
  const run = must(await db.rpc("payroll_run_create", { p_company_id: companyId, p_month: `${month}-01` }), "run") as { id: string; lines: { id: string; employee_id: string }[] };
  must(await db.rpc("payroll_run_approve", { p_company_id: companyId, p_run_id: run.id }), "approve");
  const lineId = run.lines.find((l) => l.employee_id === e1)!.id;
  const token = String(must(await db.rpc("share_link_create", { p_company_id: companyId, p_doc_type: "payslip", p_doc_id: lineId }), "share"));
  return { companyId, month, e1, e2, advanceId: adv.id, runId: run.id, token };
}

/** In print media: the document's heading is visible and the app's chrome (menu, buttons) is not. */
async function printsDocumentOnly(page: Page, heading: RegExp) {
  await page.emulateMedia({ media: "print" });
  await expect(page.getByRole("heading", { name: heading })).toBeVisible();
  await expect(page.getByRole("button", { name: /اطبع/ })).toBeHidden();
  await expect(page.getByRole("navigation", { name: /القائمة/ })).toHaveCount(0);
  await page.emulateMedia({ media: "screen" });
}

test.describe("HR on a phone", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the payslip the employee receives prints from a phone: his pay only, A4 pages", async ({ page, browser }) => {
    const w = await world(page);
    const phone = await (await browser.newContext({ viewport: PHONE, isMobile: true, hasTouch: true })).newPage();
    await phone.goto(`/share/${w.token}`);
    const heading = new RegExp(`قسيمة راتب ${w.month}`);
    await expect(phone.getByRole("heading", { name: heading })).toBeVisible();
    await expect(phone.getByTestId("slip-employee")).toHaveText("خالد عثمان");
    // 240,000 - one installment of 12,000
    await expect(phone.getByTestId("slip-net")).toContainText("228,000");
    await expect(phone.getByText("فاطمة الزين")).toHaveCount(0);
    const wide = await phone.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    expect(wide, "the payslip scrolls sideways at 390 px").toBeLessThanOrEqual(1);
    await phone.screenshot({ path: `${DIR}/payslip-390.png`, fullPage: true });
    await printsDocumentOnly(phone, heading);
    const pdf = await phone.pdf({ format: "A4", printBackground: true, path: `${DIR}/payslip-phone.pdf` });
    expect(pdf.byteLength).toBeGreaterThan(1000);
  });

  test("the HR screens fit 390 px and 1280 px", async ({ page }) => {
    test.setTimeout(180_000);
    const w = await world(page);
    const screens: [string, string][] = [
      ["hub", `/${w.companyId}/hr`], ["attendance", `/${w.companyId}/hr/attendance`], ["employees", `/${w.companyId}/hr/employees`],
      ["employee", `/${w.companyId}/hr/employees/${w.e1}`], ["advance-new", `/${w.companyId}/hr/advances/new`], ["advance", `/${w.companyId}/hr/advances/${w.advanceId}`],
      ["payroll", `/${w.companyId}/hr/payroll`], ["run", `/${w.companyId}/hr/payroll/${w.runId}`], ["reports", `/${w.companyId}/hr/reports`],
      ["settings", `/${w.companyId}/hr/settings`], ["import", `/${w.companyId}/hr/employees/import`],
    ];
    for (const [name, url] of screens) {
      for (const [size, viewport] of [["390", PHONE], ["1280", DESKTOP]] as const) {
        await page.setViewportSize(viewport);
        await page.goto(url);
        await expect(page.getByRole("heading").first()).toBeVisible();
        const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
        expect(wide, `${name} at ${size}px scrolls sideways`).toBeLessThanOrEqual(1);
        await page.screenshot({ path: `${DIR}/${name}-${size}.png`, fullPage: true });
      }
    }
    // the roll call: one tap marks the row (the gold edge), a second tap releases it
    await page.setViewportSize(PHONE);
    await page.goto(`/${w.companyId}/hr/attendance`);
    const row = page.locator('[data-testid^="att-"]').filter({ hasText: "فاطمة الزين" });
    await row.getByRole("button", { name: "إجازة" }).click();
    await expect(row).toHaveAttribute("data-marked", "true");
    await expect(row.getByLabel("نوع الإجازة")).toBeVisible();
    await page.screenshot({ path: `${DIR}/attendance-marked-390.png`, fullPage: true });
    await row.getByRole("button", { name: "إجازة" }).click();
    await expect(row).toHaveAttribute("data-marked", "false");
  });
});
