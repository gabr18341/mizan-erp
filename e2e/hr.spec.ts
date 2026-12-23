import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { recordAnyway } from "./negative-cash-dialog";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// HR (T005 Task 12) against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips). The user's chain
// (owner rule: from the menu, never a typed address, except where the test is that a typed address is refused): the owner adds employees
// and links a cashier, the branch manager records an absence on his phone and finds no «الرواتب», an advance, the month's run to its
// pay, the payslip on WhatsApp, its public page, and the payroll summary. Then the settings the owner may now change, the «دفعت مصروف»
// hint for cash wages, and a refused approve that asks to recalculate. Written for CI; not run locally (no browser or database here).
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const PHONE = { width: 390, height: 844 };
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

type World = { companyId: string; owner: SupabaseClient; branchId: string; month: string };

/** An owner with a company (onboarding gives it the HR template: leave types, pay components, hr_settings). */
async function world(page: Page): Promise<World> {
  const email = testEmail("hr-owner");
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
  if ((await owner.auth.signInWithPassword({ email, password: PASSWORD })).error) throw new Error("fixture sign-in");
  const branch = must(await owner.from("branches").select("id").eq("company_id", companyId).single(), "branch") as { id: string };
  const tz = must(await owner.from("companies").select("timezone").eq("id", companyId).single(), "company") as { timezone: string };
  const month = new Intl.DateTimeFormat("en-CA", { timeZone: tz.timezone }).format(new Date()).slice(0, 7);
  return { companyId, owner, branchId: branch.id, month };
}

/** A member the owner invites with a role on the main branch, signed up and accepted in a context of his own. */
async function memberOf(owner: Page, browser: Browser, companyId: string, role: string, viewport?: { width: number; height: number }): Promise<{ page: Page; email: string }> {
  const email = testEmail(role);
  await owner.goto(`/${companyId}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption(role);
  await owner.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await owner.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await owner.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const page = await (await browser.newContext(viewport ? { viewport, isMobile: true, hasTouch: true } : {})).newPage();
  await page.goto(link);
  await page.getByRole("link", { name: "أنشئ حساباً" }).click();
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.getByRole("button", { name: "اقبل الدعوة" }).click();
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return { page, email };
}

/** On a phone the side menu sits behind «افتح القائمة»; on a desktop that button is hidden (display:none) and the menu is already there. */
async function openMenu(page: Page) {
  const button = page.getByRole("button", { name: "افتح القائمة" });
  if (await button.isVisible()) await button.click();
}

/** The side menu's HR area, then a card of its hub. */
async function openHr(page: Page, card: string) {
  await openMenu(page);
  await page.getByRole("navigation").getByRole("link", { name: "الموارد البشرية", exact: true }).filter({ visible: true }).first().click();
  // the hub's own cards, once the hub is shown (on a phone the closing menu still shows its sublinks for a moment)
  await expect(page.getByRole("heading", { name: "الموارد البشرية", exact: true, level: 1 })).toBeVisible({ timeout: 20_000 });
  await page.getByRole("main").getByRole("navigation", { name: "الموارد البشرية", exact: true }).getByRole("link", { name: new RegExp(`^${card}`) }).first().click();
}

async function choose(page: Page, label: string, option: RegExp) {
  const box = page.getByRole("combobox", { name: label });
  await box.click();
  await page.getByRole("option", { name: option }).first().click();
}

/** «أضف موظفاً» through the screen, hired on 1 January of last year (a whole month of service). */
async function addEmployee(page: Page, name: string, phone: string, member?: RegExp) {
  await page.getByTestId("employee-add").filter({ visible: true }).click();
  // Next keeps visited pages alive but hidden (the last employee's card holds a form with the same test ids): the visible form only.
  // A new employee's form opens empty, also on a second «أضف موظفاً» (final fix wave: it opened with the last employee filled in)
  const nameField = page.getByTestId("employee-name").filter({ visible: true });
  await expect(nameField).toHaveValue("", { timeout: 20_000 });
  await nameField.fill(name);
  await page.getByTestId("employee-phone").filter({ visible: true }).fill(phone);
  const hired = page.getByLabel("تاريخ التعيين", { exact: true }).filter({ visible: true });
  await hired.fill(`01/01/${new Date().getFullYear() - 1}`);
  await hired.press("Tab");
  if (member) await choose(page, "مستخدم في النظام", member);
  await page.getByTestId("employee-save").filter({ visible: true }).click();
  await expect(page.getByText("حُفظت بيانات الموظف.").filter({ visible: true })).toBeVisible({ timeout: 20_000 });
}

test.describe("HR", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the chain: employees and a linked cashier, an absence from the manager's phone, an advance, the run to its pay, the payslip on WhatsApp, the summary", async ({ page, browser }) => {
    test.setTimeout(300_000);
    const w = await world(page);
    const cashier = await memberOf(page, browser, w.companyId, "cashier");
    const manager = await memberOf(page, browser, w.companyId, "branch_manager", PHONE);

    // 1. the owner adds two employees from the menu; the second is the cashier (a member is an employee too, H2)
    await page.goto(`/${w.companyId}`);
    await openHr(page, "الموظفون");
    await expect(page.getByRole("heading", { name: "الموظفون" })).toBeVisible();
    await addEmployee(page, "أحمد الطيب", "0912000111");
    // his salary on his card (hr.payroll.view)
    await page.getByTestId("salary-set").click();
    await page.getByTestId("salary-basic").fill("٣٠٠٬٠٠٠");
    await page.getByRole("dialog").getByRole("button", { name: "احفظ" }).click();
    await expect(page.getByTestId("salary-current")).toContainText("300,000");
    await openHr(page, "الموظفون");
    await addEmployee(page, "منى الكاشير", "0912000222", new RegExp(cashier.email.replace(/[.+]/g, "\\$&")));
    await openHr(page, "الموظفون");
    await expect(page.getByRole("link", { name: "أحمد الطيب" })).toBeVisible();
    await expect(page.getByRole("link", { name: "منى الكاشير" })).toBeVisible();

    // 2. the branch manager, on his phone: «حضور اليوم» from the menu, everyone present, one tap for Ahmed's absence
    const m = manager.page;
    await openHr(m, "حضور اليوم");
    await expect(m.getByRole("heading", { name: "حضور اليوم" })).toBeVisible();
    await expect(m.getByTestId("attendance-count")).toHaveText("الكل حاضر");
    const row = m.locator('[data-testid^="att-"]').filter({ hasText: "أحمد الطيب" });
    await row.getByRole("button", { name: "غائب" }).click();
    await expect(row).toHaveAttribute("data-marked", "true");
    await expect(m.getByTestId("attendance-count")).toHaveText("استثناء واحد");
    await m.getByTestId("attendance-save").click();
    await expect(m.getByTestId("attendance-saved")).toBeVisible({ timeout: 20_000 });
    await m.screenshot({ path: "test-results/hr/attendance-manager-390.png", fullPage: true });

    // 3. he has no «الرواتب» in the menu, and the address typed by hand says who can (carry 3)
    await openMenu(m);
    await m.getByRole("navigation").getByRole("link", { name: "الموارد البشرية", exact: true }).filter({ visible: true }).first().click();
    await expect(m.getByRole("heading", { name: "الموارد البشرية", exact: true, level: 1 })).toBeVisible({ timeout: 20_000 });
    await expect(m.getByRole("link", { name: "الرواتب" })).toHaveCount(0);
    await expect(m.getByRole("link", { name: "الموظفون" })).toHaveCount(0);
    await m.goto(`/${w.companyId}/hr/payroll`);
    await expect(m.getByText("الرواتب ليست ضمن صلاحياتك")).toBeVisible();
    await expect(m.getByText("300,000")).toHaveCount(0);

    // 4. an advance of 30,000 in 3 installments from this month
    await openHr(page, "السلف");
    await page.getByTestId("advance-new").click();
    await choose(page, "الموظف", /أحمد الطيب/);
    await page.getByTestId("advance-amount").fill("30000");
    await page.getByTestId("advance-count").fill("3");
    await page.getByLabel("يبدأ الخصم من شهر").selectOption(w.month);
    await expect(page.getByRole("table", { name: "جدول الأقساط" }).getByText("10,000").first()).toBeVisible();
    await page.getByTestId("advance-submit").click();
    await recordAnyway(page); // the box is empty
    await expect(page.getByTestId("advance-done")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByTestId("inst-1")).toContainText("مجدول");
    // a new advance opens empty (final fix wave 2: it reopened with this employee and amount under a fresh request id, so a second
    // press recorded a second advance)
    await openHr(page, "السلف");
    await page.getByTestId("advance-new").filter({ visible: true }).click();
    await expect(page.getByRole("combobox", { name: "الموظف" })).toHaveValue("", { timeout: 20_000 });
    await expect(page.getByTestId("advance-amount").filter({ visible: true })).toHaveValue("");
    await expect(page.getByTestId("advance-submit").filter({ visible: true })).toBeEnabled();

    // 5. the month's run: create, a bonus with its reason, approve, pay everyone
    await openHr(page, "الرواتب");
    await page.getByLabel("الشهر", { exact: true }).selectOption(w.month);
    await page.getByTestId("run-create").click();
    await expect(page.getByRole("table", { name: "سطور المسير" })).toBeVisible({ timeout: 20_000 });
    const line = page.getByRole("row").filter({ hasText: "أحمد الطيب" });
    await line.getByRole("button", { name: "عدّل" }).click();
    await page.getByTestId("adjust-amount").fill("5000");
    await page.getByTestId("adjust-reason").fill("حافز الجرد");
    await page.getByRole("dialog").getByRole("button", { name: "أضف التعديل" }).click();
    await expect(page.getByRole("dialog")).toHaveCount(0);
    // 300,000 - 10,000 absence + 5,000 bonus - 10,000 installment
    await page.getByTestId("run-recalc").click();
    await expect(page.locator('[data-testid^="net-"]').filter({ hasText: "285,000" })).toHaveCount(1, { timeout: 20_000 });
    await page.getByTestId("run-approve").click();
    await page.getByRole("dialog").getByRole("button", { name: "اعتمد المسير" }).click();
    await expect(page.getByTestId("run-notice")).toContainText("اعتُمد المسير", { timeout: 20_000 });
    await page.getByTestId("run-pay").click();
    await page.getByRole("dialog").getByRole("button", { name: /اصرف/ }).click();
    await recordAnyway(page); // the advance left it below zero
    await expect(page.getByTestId("run-notice")).toContainText("صُرف", { timeout: 20_000 });

    // 6. the payslip on WhatsApp (wa.me answered here, never the live site)
    let sent = "";
    await page.context().route("https://wa.me/**", (r) => { sent = r.request().url(); return r.fulfill({ body: "" }); });
    const popup = page.waitForEvent("popup");
    await page.getByRole("row").filter({ hasText: "أحمد الطيب" }).getByRole("button", { name: "أرسل القسيمة" }).click();
    await (await popup).waitForURL(/^https:\/\/wa\.me\//, { timeout: 20_000 });
    await expect.poll(() => sent).toMatch(/^https:\/\/wa\.me\/249912000111\?text=/);
    const text = new URL(sent).searchParams.get("text") ?? "";
    expect(text).toContain("أحمد الطيب");
    expect(text).not.toContain("285");
    const link = text.match(/https?:\/\/\S+\/share\/[A-Za-z0-9_-]+/)?.[0];
    expect(link).toBeTruthy();

    // 7. the public link opens without a session: his pay only
    const anon = await (await browser.newContext()).newPage();
    await anon.goto(link!);
    await expect(anon.getByRole("heading", { name: new RegExp(`قسيمة راتب ${w.month}`) })).toBeVisible();
    await expect(anon.getByTestId("slip-employee")).toHaveText("أحمد الطيب");
    await expect(anon.getByTestId("slip-net")).toContainText("285,000");
    await expect(anon.getByText("منى الكاشير")).toHaveCount(0);

    // 8. the effect in the report: the payroll summary's net
    await openHr(page, "تقارير الموارد البشرية");
    await expect(page.getByText("ملخص الرواتب").first()).toBeVisible();
    await expect(page.getByRole("table").getByText("285,000").first()).toBeVisible();
  });

  test("the settings the owner may change, and the «دفعت مصروف» hint for cash wages", async ({ page }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}`);
    await openHr(page, "إعدادات الموارد البشرية");
    await expect(page.getByText("المسير المعتمد لا يتغيّر")).toBeVisible();
    await page.getByTestId("settings-overtime").fill("2");
    await page.getByTestId("settings-save").click();
    await expect(page.getByTestId("settings-saved")).toBeVisible({ timeout: 20_000 });
    await page.getByTestId("leave-edit-ANNUAL").click();
    await page.getByTestId("dialog-days").fill("25");
    await page.getByRole("dialog").getByRole("button", { name: "احفظ" }).click();
    await expect(page.getByTestId("leave-ANNUAL")).toContainText("25");
    const s = must(await w.owner.from("hr_settings").select("overtime_rate").eq("company_id", w.companyId).single(), "settings") as { overtime_rate: number };
    expect(Number(s.overtime_rate)).toBe(2);

    // H20: the company has an employee; «أجور العمال» (5214) says to use the payroll
    must(await w.owner.rpc("employee_upsert", { p_company_id: w.companyId, p_employee: { full_name: "عامل", branch_id: w.branchId, hired_on: "2025-01-01" } }), "employee");
    await page.getByRole("link", { name: "دفعت مصروف" }).filter({ visible: true }).first().click();
    // the expense type is the searchable combobox (as in accounting.spec.ts), not a <select>
    await pickOption(selectField(page, "نوع المصروف"), "أجور العمال");
    await expect(page.getByTestId("expense-payroll-hint")).toContainText("لا تُسجّل الراتب مرتين");
    await expect(page.getByRole("link", { name: "افتح الرواتب" })).toBeVisible();
  });

  test("an approve refused because the month moved asks to recalculate; a run of the month twice opens the first", async ({ page }) => {
    const w = await world(page);
    const e1 = must(await w.owner.rpc("employee_upsert", { p_company_id: w.companyId, p_employee: { full_name: "الأول", branch_id: w.branchId, hired_on: "2025-01-01" } }), "e1") as { id: string };
    must(await w.owner.rpc("employee_salary_set", { p_company_id: w.companyId, p_employee_id: e1.id, p_salary: { effective_from: "2025-01-01", basic: 100000 } }), "salary");
    const run = must(await w.owner.rpc("payroll_run_create", { p_company_id: w.companyId, p_month: `${w.month}-01` }), "run") as { id: string; number: string };
    // someone joins the month after the draft was prepared
    must(await w.owner.rpc("employee_upsert", { p_company_id: w.companyId, p_employee: { full_name: "الجديد", branch_id: w.branchId, hired_on: "2025-02-01" } }), "e2");
    await page.goto(`/${w.companyId}`);
    await openHr(page, "الرواتب");
    await page.getByRole("link", { name: run.number }).click();
    await page.getByTestId("run-approve").click();
    await page.getByRole("dialog").getByRole("button", { name: "اعتمد المسير" }).click();
    await expect(page.getByTestId("run-notice")).toContainText("أعد الحساب", { timeout: 20_000 });
    await page.getByRole("button", { name: "أعد الحساب" }).first().click();
    await expect(page.getByRole("row").filter({ hasText: "الجديد" })).toBeVisible({ timeout: 20_000 });
    // the same month again: the existing run is offered
    await openHr(page, "الرواتب");
    await page.getByLabel("الشهر", { exact: true }).selectOption(w.month);
    await page.getByTestId("run-create").click();
    await expect(page.getByTestId("hr-error")).toContainText("يوجد مسير لهذا الشهر");
    await page.getByRole("link", { name: "افتح المسير الموجود" }).click();
    await expect(page.getByRole("heading", { name: run.number })).toBeVisible();
  });
});
