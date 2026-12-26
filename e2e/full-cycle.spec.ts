import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { recordAnyway } from "./negative-cash-dialog";
import { clickHydrated, hydrated } from "./hydration";
import { closeNotices } from "./notice";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T007b Task 16: the purchases cycle and the payroll cycle through the screens, to the three reports, with the figures of the pgTAP tests
// supabase/tests/full_cycle/purchases_cycle.test.sql (fcp_*) and payroll_cycle.test.sql (fcy_*). It replaces the owner's manual trial
// (tasks/T007-manual-trial.md). Owner rule: from the dashboard and the menus and lists, never a typed address to a document.
//
// The master data the scenario starts from (the second branch, the dollar box, the supplier, the two items, the two employees and their
// salaries, the dollar rates, and the earlier order that gives item B its last supplier) is set through the owner's own session with the RPCs
// the screens call; every document of the scenario (invoices, return, payment, shortages order, advance, attendance, payroll run, its pay,
// the cancelled voucher) and the three reports go through the screens.
//
// The screen rates are «now» rates, so the purchases run on one day: the invoice at 2,600, then the rate becomes 2,700 before the payment
// (the figures of fcp_01..fcp_06 do not depend on the days). The payroll runs this month (an advance from the screen starts this month at the
// earliest); E2's two absent days are the 1st and the 2nd of the month, so on the 1st of a month the test skips with that reason.
// Written for CI; not run where it was written (no browser there): every locator was read against src/i18n/ar.json and the components.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
const PICKER = "ابحث عن صنف أو امسح الباركود";
const ITEM_A = "سكر تجربة الدورة";
const ITEM_B = "دقيق تجربة الدورة";
const SUPPLIER = "مورد الدورة";
const USD_BOX = "صندوق الدولار";
const E1 = "موظف أ";
const E2 = "موظف ب";

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

/** A literal "starts with" matcher: the text is escaped, never read as a pattern (UI text can hold brackets, slashes, dots). */
const startsWith = (text: string) => new RegExp(`^${text.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&")}`);

type World = {
  companyId: string; owner: SupabaseClient; month: string; year: number; day: number;
  mainWarehouse: string; e1Code: string; e2Code: string;
  a: { id: string; code: string }; b: { id: string; code: string };
};

/** The owner's company through sign-up and onboarding, and the master data of the scenario (see the header). */
async function world(page: Page): Promise<World> {
  const email = testEmail("cycle-owner");
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("بقالة الدورة");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const companyId = page.url().split("/").pop()!;
  const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  if ((await owner.auth.signInWithPassword({ email, password: PASSWORD })).error) throw new Error("fixture sign-in");
  const p_company_id = companyId;
  const main = must(await owner.from("branches").select("id").eq("company_id", companyId).single(), "branch") as { id: string };
  const wh = must(await owner.from("warehouses").select("id").eq("company_id", companyId).eq("kind", "normal").eq("branch_id", main.id).single(), "warehouse") as { id: string };
  const tz = must(await owner.from("companies").select("timezone").eq("id", companyId).single(), "company") as { timezone: string };
  const today = new Intl.DateTimeFormat("en-CA", { timeZone: tz.timezone }).format(new Date());
  // B2: a second branch (its warehouse comes with it)
  const b2 = must(await owner.rpc("branch_upsert", { p_company_id, p_branch: { code: "B2", name_ar: "فرع الثاني" } }), "branch_upsert") as { id: string };
  // the dollar rate of the invoice (fcp_01: 2,600); the payment's 2,700 is set later in the test
  must(await owner.rpc("exchange_rate_set", { p_company_id, p_currency: "USD", p_rate: 2600 }), "rate 2600");
  must(await owner.rpc("cash_account_upsert", { p_company_id, p_cash_account: { kind: "cash", branch_id: main.id, currency: "USD", name: USD_BOX } }), "usd box");
  const sup = must(await owner.rpc("supplier_upsert", { p_company_id, p_supplier: { name: SUPPLIER, currency: "USD", payment_terms_days: 30, phone: "0912000333" } }), "supplier") as { id: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const item = async (name: string, extra: Record<string, unknown>) => {
    const code = `FC${stamp().slice(-7)}`;
    const r = must(await owner.rpc("item_upsert", { p_company_id, p_item: {
      code, name_ar: name, kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
      units: [{ unit_id: unit.id, factor: 1 }], ...extra,
    } }), "item_upsert") as { id: string };
    return { id: r.id, code };
  };
  const a = await item(ITEM_A, {});
  const b = await item(ITEM_B, { min_stock: 10 });
  // B's last supplier (purchase_order_from_shortages names none for an item never bought: fcp_05): an earlier order, sent, closed unfilled
  const po = must(await owner.rpc("purchase_order_save", { p_company_id, p_order: { warehouse_id: wh.id, supplier_id: sup.id, lines: [{ item_id: b.id, qty: 5 }] } }), "order") as { id: string };
  must(await owner.rpc("purchase_order_save", { p_company_id, p_order: { id: po.id, status: "sent" } }), "order sent");
  must(await owner.rpc("purchase_order_close", { p_company_id, p_order_id: po.id, p_reason: "لم يورد المورد" }), "order closed");
  // E1 in the main branch on 300,000, E2 in B2 on 450,000, both hired on 1 January of last year (a whole month of service)
  const year = Number(today.slice(0, 4));
  const hired = `${year - 1}-01-01`;
  const employee = async (full_name: string, branch_id: string, basic: number) => {
    const e = must(await owner.rpc("employee_upsert", { p_company_id, p_employee: { full_name, branch_id, hired_on: hired } }), full_name) as { id: string };
    must(await owner.rpc("employee_salary_set", { p_company_id, p_employee_id: e.id, p_salary: { effective_from: hired, basic } }), `${full_name} salary`);
    return (must(await owner.from("employees").select("code").eq("id", e.id).single(), "code") as { code: string }).code;
  };
  const e1Code = await employee(E1, main.id, 300000);
  const e2Code = await employee(E2, b2.id, 450000);
  return { companyId, owner, month: today.slice(0, 7), year, day: Number(today.slice(8, 10)), mainWarehouse: wh.id, e1Code, e2Code, a, b };
}

/** The side menu's area (from the dashboard or any page), then a card of its hub, matched from the start of its name, literally. */
async function openArea(page: Page, area: string, card: string, first = false) {
  const link = page.getByRole("navigation").getByRole("link", { name: area, exact: true }).filter({ visible: true }).first();
  const heading = page.getByRole("heading", { name: area, exact: true, level: 1 });
  if (first) await clickHydrated(link);
  else await link.click();
  // a click on the menu can be held by a page's LeaveGuard while a save's refresh is still on its way (see the attendance step, which waits
  // for that); the click is repeated until the hub's heading shows, and a click that did land only leads to the same hub again
  await expect(async () => {
    if (!(await heading.isVisible())) await link.click();
    await expect(heading).toBeVisible({ timeout: 5_000 });
  }).toPass({ timeout: 30_000 });
  await page.getByRole("main").getByRole("navigation", { name: area, exact: true }).getByRole("link", { name: startsWith(card) }).first().click();
}

async function addItem(page: Page, code: string, name: string, qty: string, price: string) {
  const picker = page.getByRole("combobox", { name: PICKER });
  await picker.fill(code);
  await picker.press("Enter");
  await expect(page.getByLabel(`كمية ${name}`)).toBeVisible({ timeout: 20_000 });
  await page.getByLabel(`كمية ${name}`).fill(qty);
  await page.getByLabel(`سعر شراء ${name}`).fill(price);
}

/** The trial balance row of an account code (a code of digits only). */
const tbRow = (page: Page, code: string): Locator => page.getByRole("row").filter({ hasText: new RegExp(`(^|\\D)${code}(\\D|$)`) }).first();

test.describe("full cycle: purchases and payroll against the written figures (T007b Task 16)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("purchases (USD invoice with freight, return, payment with a discount, shortages to a received order) and payroll (advance, absences, run, pay, a cancelled voucher), then the trial balance, the payables and the payroll summary", async ({ page }) => {
    test.setTimeout(600_000);
    const w = await world(page);
    test.skip(w.day < 2, "E2's two absent days are the 1st and the 2nd of this month: on the 1st the 2nd is still ahead (attendance_record refuses a future absence)");

    // ---------------------------------------------------------------- purchases 1 (fcp_01): the invoice, 10 x 10 USD + freight 26,000 SDG
    await page.goto(`/${w.companyId}`);
    await openArea(page, "المشتريات", "فواتير المشتريات", true);
    await page.getByRole("link", { name: "فاتورة جديدة" }).filter({ visible: true }).first().click();
    await pickOption(selectField(page, "المورد"), SUPPLIER);
    // two branches, «all branches» in the shell: a new document starts in the main branch (R42, documentBranchId), not in the first warehouse
    // flagged default-for-sales (B2's, «فرع الثاني»), where this form opened until T007c
    await expect(page.getByLabel("المخزن المستلم"), "a new purchase invoice starts in the main branch's warehouse (documentBranchId)").toHaveValue(w.mainWarehouse);
    await page.getByLabel("رقم فاتورة المورد").fill("T-1");
    await addItem(page, w.a.code, ITEM_A, "10", "10");
    await page.getByRole("button", { name: "أضف مصروفاً" }).click();
    await page.getByLabel("البيان").fill("نقل");
    await page.getByLabel("المبلغ (جنيه)").fill("26000");
    await expect(page.getByTestId("extra-shares")).toContainText("26,000");
    await page.getByRole("radio", { name: "آجل (على حساب المورد)" }).check();
    await page.getByRole("button", { name: "رحّل الفاتورة" }).click();
    await recordAnyway(page); // the freight leaves the pound box, which is empty
    await expect(page.getByTestId("purchase-posted")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: "افتح الفاتورة" }).click();
    // total 10 x 10 = 100 USD; A's unit cost 10 x 2,600 + 26,000 / 10 = 28,600 (purchase_invoice_post; fcp_01)
    await expect(page.getByTestId("pinv-total")).toContainText("100");
    await expect(page.getByRole("cell", { name: "28,600" }).first()).toBeVisible();

    // ---------------------------------------------------------------- purchases 2 (fcp_02): return 2 from the invoice's page
    await page.getByRole("link", { name: "أرجع بضاعة" }).click();
    await page.getByLabel(`كمية ${ITEM_A} المرتجعة`).fill("2");
    await page.getByRole("button", { name: "سجّل المرتجع" }).click();
    const confirm = page.getByRole("dialog", { name: "تسجيل مرتجع البضاعة" });
    await expect(confirm).toContainText("لا يمكن التراجع عنه");
    await confirm.getByRole("button", { name: "نعم، سجّل" }).click();
    await expect(page.getByTestId("return-saved")).toBeVisible({ timeout: 20_000 });
    // 2 x 10 = 20 USD back at the invoice's rate (purchase_return_post)
    await expect(page.getByTestId("return-total")).toContainText("20");

    // ---------------------------------------------------------------- purchases 3 (fcp_03): the rate becomes 2,700; pay 75 USD + 5 discount
    must(await w.owner.rpc("exchange_rate_set", { p_company_id: w.companyId, p_currency: "USD", p_rate: 2700 }), "rate 2700");
    await openArea(page, "المشتريات", "علينا للموردين");
    // 100 - 20 = 80 USD owed (report_ap_aging)
    await expect(page.getByTestId("payables-total-USD")).toContainText("80");
    await page.getByRole("link", { name: `سدّد ${SUPPLIER}` }).click();
    await expect(page.getByRole("combobox", { name: "المورد" })).toHaveValue(startsWith(SUPPLIER));
    await page.getByLabel("من صندوق أو بنك").selectOption({ label: `${USD_BOX} (USD)` });
    await page.getByLabel(/^المبلغ/).fill("75");
    await page.getByLabel(/^خصم مكتسب/).fill("5");
    await page.getByRole("button", { name: "سدّد", exact: true }).click();
    await recordAnyway(page); // 75 dollars out of an empty dollar box: the finding T008 answers
    await expect(page.getByTestId("payment-done")).toContainText("سُجّل السداد", { timeout: 20_000 });

    // ---------------------------------------------------------------- purchases 4 (fcp_04): his statement closes at 0
    await openArea(page, "المشتريات", "الموردون");
    await page.getByRole("link", { name: SUPPLIER, exact: true }).first().click();
    await page.getByRole("link", { name: "كشف الحساب" }).click();
    await expect(page.getByTestId("statement-closing")).toHaveText(/^0/);

    // ---------------------------------------------------------------- purchases 5 (fcp_05): shortages to an order of 20, received 12 + 8
    await page.goto(`/${w.companyId}`);
    // the test id sits on the card's <output>; the React handler is on the card's link around it (KpiCard), so wait on and click the link
    await clickHydrated(page.getByRole("link").filter({ has: page.getByTestId("kpi-low-stock") }));
    await expect(page).toHaveURL(/\/inventory\/reports\/low-stock/);
    await page.getByRole("link", { name: "حوّل النقص إلى أوامر شراء" }).click();
    // the link opens «أوامر الشراء» with its «حوّل النقص إلى أوامر» card (ShortagesToOrders). Wait for that page before touching its field:
    // the low-stock report has its own (searchable, hidden) «المخزن» filter, and the card's field is a native <select> controlled by React.
    await expect(page).toHaveURL(/\/purchases\/orders(\?|$)/);
    const runShortages = page.getByRole("button", { name: "أنشئ الأوامر", exact: true });
    await hydrated(runShortages);
    const shortagesWarehouse = page.locator("select").and(page.getByLabel("المخزن", { exact: true }));
    // B is short in both branches' warehouses (an item's minimum): the order is made for the main branch's warehouse, chosen and asserted
    await shortagesWarehouse.selectOption(w.mainWarehouse);
    await expect(shortagesWarehouse).toHaveValue(w.mainWarehouse);
    await runShortages.click();
    await expect(page.getByTestId("shortage-orders")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: /^PO-/ }).filter({ visible: true }).first().click();
    // R54: 10 x 2 - 0 = 20 (purchase_order_from_shortages)
    await expect(page.getByTestId(`poline-${w.b.code}`)).toContainText("20");
    const poNumber = (await page.getByRole("heading", { level: 1 }).innerText()).match(/PO-[A-Za-z0-9-]*\d/)?.[0] ?? "";
    expect(poNumber).not.toBe("");
    await page.getByRole("link", { name: "عدّل الأمر" }).click();
    await page.getByRole("button", { name: "احفظ وجهّزه للإرسال" }).click();
    await expect(page).toHaveURL(/\/purchases\/orders\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    for (const qty of ["12", "8"]) {
      await page.getByRole("link", { name: "سجّل فاتورة المورد" }).click();
      await page.getByLabel(`كمية ${ITEM_B}`).filter({ visible: true }).fill(qty);
      await page.getByLabel(`سعر شراء ${ITEM_B}`).filter({ visible: true }).fill("10");
      // paid in full from the dollar box (the only box in the supplier's currency): the supplier stays at 0
      await page.getByRole("radio", { name: "دفعت المبلغ كله" }).check();
      await expect(page.getByLabel("الصندوق أو البنك")).toHaveValue(/.+/);
      await page.getByRole("button", { name: "رحّل الفاتورة" }).click();
      await recordAnyway(page); // paid from the dollar box, below zero already
      await expect(page.getByTestId("purchase-posted")).toBeVisible({ timeout: 20_000 });
      if (qty === "12") {
        await openArea(page, "المشتريات", "أوامر الشراء");
        await page.getByRole("main").getByRole("link", { name: poNumber, exact: true }).first().click();
      }
    }
    const order = must(await w.owner.from("purchase_orders").select("status").eq("company_id", w.companyId).eq("number", poNumber).single(), "order") as { status: string };
    expect(order.status).toBe("received");

    // ---------------------------------------------------------------- payroll 1 (fcy_01): an advance to E1 of 90,000 in 3, from this month
    await openArea(page, "الموارد البشرية", "السلف");
    await page.getByTestId("advance-new").filter({ visible: true }).click();
    await pickOption(selectField(page, "الموظف"), E1);
    await page.getByTestId("advance-amount").filter({ visible: true }).fill("90000");
    await page.getByTestId("advance-count").filter({ visible: true }).fill("3");
    await page.getByLabel("يبدأ الخصم من شهر").selectOption(w.month);
    // 90,000 / 3 = 30,000 an installment (advance_create)
    await expect(page.getByRole("table", { name: "جدول الأقساط" }).getByText("30,000").first()).toBeVisible();
    await page.getByTestId("advance-submit").click();
    await recordAnyway(page); // the pound box is empty
    await expect(page.getByTestId("advance-done")).toBeVisible({ timeout: 20_000 });

    // ---------------------------------------------------------------- payroll 2 (fcy_02): E2 absent on the 1st and the 2nd of the month
    await openArea(page, "الموارد البشرية", "حضور اليوم");
    for (const d of ["01", "02"]) {
      // the second day is chosen on the same page, in its «اليوم» field (the page reloads on ?day=)
      const day = page.getByLabel("اليوم", { exact: true });
      await day.fill(`${d}/${w.month.slice(5, 7)}/${w.year}`);
      await day.press("Tab");
      await expect(page).toHaveURL(new RegExp(`[?&]day=${w.month}-${d}`), { timeout: 20_000 });
      // the day's form is a fresh one (AttendanceToday is keyed on the day): no «saved» left from the day before
      await closeNotices(page); // the first day's note stays a few seconds (T014-2)
      await expect(page.getByTestId("attendance-saved")).toHaveCount(0);
      await page.getByTestId(`absent-${w.e2Code}`).click();
      await page.getByTestId("attendance-save").click();
      await expect(page.getByTestId("attendance-saved")).toBeVisible({ timeout: 20_000 });
      // the save refreshes the page's stored day; until it is back the form still counts as edited and its LeaveGuard holds a click on the
      // menu behind «leave without saving?» (CI lost two runs there). Nothing left to save = the save button is off again.
      await expect(page.getByTestId("attendance-save")).toBeDisabled({ timeout: 20_000 });
    }

    // ---------------------------------------------------------------- payroll 3 (fcy_01..03): the month's run for all branches, approved
    await openArea(page, "الموارد البشرية", "الرواتب");
    // the run's own «الفرع» field, in the page (the side menu has the shell's branch switcher, also named «الفرع»)
    const runForm = page.getByRole("main");
    await runForm.getByLabel("الشهر", { exact: true }).selectOption(w.month);
    await runForm.getByLabel("الفرع", { exact: true }).selectOption("");
    await expect(runForm.getByLabel("الفرع", { exact: true })).toHaveValue("");
    await page.getByTestId("run-create").click();
    await expect(page.getByRole("table", { name: "سطور المسير" })).toBeVisible({ timeout: 20_000 });
    // the money cells read «270,000 ج.س» (figure, then the currency); E1: 300,000 - 30,000 (installment) = 270,000; E2: 450,000 - 450,000 / 30 x 2 = 420,000 (private.payroll_run_compute)
    await expect(page.getByTestId(`net-${w.e1Code}`)).toHaveText(startsWith("270,000"));
    await expect(page.getByTestId(`net-${w.e2Code}`)).toHaveText(startsWith("420,000"));
    await expect(page.getByTestId("run-net")).toHaveText(startsWith("690,000"));
    await page.getByTestId("run-approve").click();
    await page.getByRole("dialog").getByRole("button", { name: "اعتمد المسير" }).click();
    await expect(page.getByTestId("run-notice")).toContainText("اعتُمد المسير", { timeout: 20_000 });

    // ---------------------------------------------------------------- payroll 4 (fcy_04): E1, then E2, each in his own voucher
    const vouchers: string[] = [];
    for (const name of [E1, E2]) {
      await page.getByTestId("run-pay").click();
      const dialog = page.getByRole("dialog", { name: "صرف الرواتب" });
      await dialog.getByRole("radio", { name: "موظفون أختارهم" }).check();
      await dialog.getByRole("checkbox", { name: name }).check();
      await dialog.getByRole("button", { name: /^اصرف/ }).click();
      await recordAnyway(page);
      // «صُرف {amount} بالسند {number}.»: wait for this payment's own voucher (the first payment's notice is still there until the second lands)
      const voucherOf = async () => ((await page.getByTestId("run-notice").innerText().catch(() => "")).match(/PAY-[A-Za-z0-9-]*\d/)?.[0] ?? "");
      await expect.poll(async () => { const v = await voucherOf(); return v !== "" && !vouchers.includes(v); }, { message: `${name}'s pay voucher`, timeout: 20_000 }).toBe(true);
      vouchers.push(await voucherOf());
    }
    expect(vouchers.every((v) => v !== "")).toBe(true);
    // E2's voucher cancelled from the vouchers list: the run gets his 420,000 back
    await openArea(page, "الحسابات", "السندات");
    await page.getByRole("button", { name: `ألغِ السند ${vouchers[1]}`, exact: true }).click();
    const cancel = page.getByRole("dialog", { name: `ألغِ السند ${vouchers[1]}` });
    await cancel.getByLabel("سبب الإلغاء").fill("صُرف بالخطأ");
    await cancel.getByRole("button", { name: "ألغِ السند", exact: true }).click();
    await expect(cancel).toHaveCount(0, { timeout: 20_000 });
    const run = must(await w.owner.from("payroll_runs").select("status").eq("company_id", w.companyId).eq("kind", "regular").single(), "run") as { status: string };
    expect(run.status).toBe("approved");

    // ---------------------------------------------------------------- report 1: the payroll summary (fcy_05)
    await openArea(page, "الموارد البشرية", "تقارير الموارد البشرية");
    await expect(page.getByText("ملخص الرواتب").first()).toBeVisible();
    const summary = page.getByRole("main").getByRole("table").first();
    // net 270,000 + 420,000 = 690,000; paid 270,000; outstanding 420,000 (report_payroll_summary)
    await expect(summary).toContainText("690,000");
    await expect(summary).toContainText("270,000");
    await expect(summary).toContainText("420,000");

    // ---------------------------------------------------------------- report 2: what we owe the suppliers (report_ap_aging; fcp_04, fcp_06)
    await openArea(page, "المشتريات", "علينا للموردين");
    await expect(page.getByText("لا شيء علينا للموردين الآن.")).toBeVisible({ timeout: 20_000 });

    // ---------------------------------------------------------------- report 3: the trial balance (fcp_06, fcy_04)
    await openArea(page, "الحسابات", "التقارير");
    await page.getByRole("main").getByRole("link", { name: startsWith("ميزان المراجعة") }).first().click();
    await expect(page.getByText("الميزان متوازن")).toBeVisible({ timeout: 20_000 });
    // 1141: 8 x 28,600 + 20 x 27,000 = 768,800; 4214: the 5 USD discount at 2,700 = 13,500; 5511: 80 x (2,700 - 2,600) = 8,000;
    // 2121: E2's net 420,000 after his voucher was cancelled
    await expect(tbRow(page, "1141")).toContainText("768,800.00");
    await expect(tbRow(page, "4214")).toContainText("13,500.00");
    await expect(tbRow(page, "5511")).toContainText("8,000.00");
    await expect(tbRow(page, "2121")).toContainText("420,000.00");
  });
});
