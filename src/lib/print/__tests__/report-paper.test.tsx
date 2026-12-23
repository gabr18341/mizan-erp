import { readdirSync, readFileSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("./paper")).mocks.shell);

import AccountingReport from "@/app/(app)/[companyId]/accounting/reports/[report]/page";
import HrReports from "@/app/(app)/[companyId]/hr/reports/page";
import StockReport from "@/app/(app)/[companyId]/inventory/reports/[report]/page";
import PurchaseReports from "@/app/(app)/[companyId]/purchases/reports/page";
import SupplierStatement from "@/app/(app)/[companyId]/purchases/suppliers/[id]/statement/page";
import CustomerStatement from "@/app/(app)/[companyId]/sales/customers/[id]/statement/page";
import SalesReports from "@/app/(app)/[companyId]/sales/reports/page";
import { sampleShell } from "@/app/design/sample";
import { at, db, reportOf, reset, route, text } from "./paper";

// The printed reports and statements, from the answer of their RPC through the page to the paper: whose they are, what they cover (branch, days,
// a part of the lines), and each figure in its own column.
const C = "33333333-3333-4333-8333-333333333333", D = "aaaaaaaa-0000-4000-8000-00000000000d", ACCOUNT = "aaaaaaaa-0000-4000-8000-00000000000a";
const [B1, B2] = sampleShell.branches.map((b) => b.id);
const can = { ...sampleShell.can, purchaseInvoice: true, purchaseOrder: true, purchaseReturn: true, purchasePayment: true, suppliersManage: true, hrPayrollView: true, hrPayrollPrepare: true, hrPayrollPost: true, hrEmployeesView: true, hrAttendance: true, reports: true };
const limited = (ids: string[]) => { at.shell = { ...sampleShell, can, allBranches: false, branches: sampleShell.branches.filter((b) => ids.includes(b.id)) }; };
const accounting = (report: string, query: Record<string, string> = {}) => route(AccountingReport, { companyId: C, report }, query);
const page = (Page: unknown, query: Record<string, string> = {}) => route(Page, { companyId: C, id: D }, query);

beforeEach(() => {
  reset();
  at.shell = { ...sampleShell, can };
  const account = { id: ACCOUNT, code: "1111", name_ar: "الخزينة", name_en: null, type: "asset", is_group: false, parent_id: null, currency: null, normal_balance: "debit", system_key: null, is_control: false, is_active: true };
  db.tables = {
    companies: [{ id: C, name: "الشركة", legal_name: "الشركة المحدودة", name_en: "The Co", tax_number: "TAX-NOW", commercial_registration: "CR-NOW", address: "شارع 9", city: null, country: null, phone: null, email: null, logo_path: null, timezone: "Africa/Khartoum", settings: {} }],
    accounts: [account], cash_accounts: [], customers: [{ id: D, code: "C-3", name: "العميل", currency: "SDG", phone: "0922", tax_number: "TAX-C", commercial_registration: "CR-C", address: "بحري" }], suppliers: [{ id: D, code: "S-3", name: "المورد", currency: "SDG", phone: "0933", tax_number: "TAX-S", commercial_registration: null, address: null, is_active: true }],
    warehouses: [{ id: "w1", code: "W1", name_ar: "المخزن الكبير", name_en: null, branch_id: B1, is_active: true }], item_categories: [],
  };
  const row = { account_id: ACCOUNT, parent_id: null, code: "1111", name_ar: "الخزينة", name_en: null, type: "asset", is_group: false, level: 4, system_key: null, opening: 11, debit: 102, credit: 33, balance: 80, closing_debit: 80, closing_credit: 0 };
  db.rpc = {
    report_trial_balance: { from: "2026-01-01", to: "2026-11-30", rows: [row], totals: { opening: 11, debit: 104, credit: 35, closing_debit: 86, closing_credit: 87, balanced: true }, warnings: [{ code: "OPENING_NOT_ZERO", balance: -250, side: "credit" }] },
    report_income_statement: { from: "2026-01-02", to: "2026-11-29", rows: [{ ...row, type: "revenue", balance: 5001 }], totals: { revenue: 5001, expense: 1203, net_income: 3798 }, warnings: [] },
    report_balance_sheet: { as_of: "2026-11-28", rows: [row], totals: { assets: 80, liabilities: 30, equity: 41, current_year_earnings: 9, liabilities_and_equity: 71, difference: 0, balanced: true }, warnings: [] },
    report_general_ledger: { from: "2026-02-01", to: "2026-02-27", limit: 50, account: { id: ACCOUNT, code: "1111", name_ar: "الخزينة", name_en: null, type: "asset", is_group: false }, opening_balance: 11, closing_balance: 80, next: null, totals: { opening: 11, debit: 102, credit: 33, closing: 80 },
      rows: [{ entry_id: "e", number: "JV-5", entry_date: "2026-02-03", line_no: 1, account_code: "1111", branch_id: B1, source_type: "manual", description: "وصف", memo: null, currency: "SDG", amount_currency: 102, debit: 102, credit: 0, balance: 113 }] },
    report_cash_movement: { from: "2026-03-01", to: "2026-03-30", rows: [{ cash_account_id: "x", code: "1111", name: "الخزينة", kind: "cash", currency: "SDG", branch_name: "الفرع الرئيسي", opening: 12, in: 203, out: 34, closing: 181 }], totals: { opening: 12, in: 203, out: 34, closing: 181 } },
    report_tax: { from: "2026-04-01", to: "2026-04-29", rows: [{ account_id: "t", code: "2131", name_ar: "ضريبة المبيعات", name_en: null, kind: "output", debit: 5, credit: 96, net: 91 }], totals: { output: 91, input: 32, net_payable: 59 } },
    report_fx_differences: { from: "2026-05-01", to: "2026-05-30", rows: [{ key: "fx_gain", account_id: "f", code: "4211", name_ar: "أرباح العملة", name_en: null, debit: 7, credit: 78, amount: 71 }], totals: { fx_gain: 71, fx_loss: 22, net: 49 } },
    report_interbranch: { as_of: "2026-06-30", rows: [{ branch_id: B1, branch_name: "الفرع الرئيسي", counterparty_branch_id: B2, counterparty_name: "فرع الخرطوم", balance: 505, side: "debit" }], pairs: [], totals: { company_balance: 0 }, warnings: [] },
    report_sales_summary: { from: "2026-07-01", to: "2026-07-30", group_by: "day", truncated: false, totals: { invoices: 9, sales: 5001, returns: 302, net: 4699 }, rows: [{ key: "2026-07-04", label: "2026-07-04", invoices: 8, sales: 4001, returns: 203, net: 3798 }] },
    report_item_profitability: { from: "2026-07-02", to: "2026-07-29", truncated: true, totals: { sales: 901, cost: 602, margin: 299 }, rows: [{ key: "i", label: "أسمنت", code: "CEM", qty: 3.5, sales: 801, cost: 502, margin: 298, margin_pct: 37.2 }] },
    report_purchases_summary: { from: "2026-08-01", to: "2026-08-30", group_by: "day", truncated: false, totals: { invoices: 7, purchases: 6001, returns: 402, net: 5599 }, rows: [{ key: "2026-08-04", label: "2026-08-04", invoices: 6, purchases: 5001, returns: 303, net: 4698 }] },
    report_ap_aging: { branch_scoped: false, truncated: true, rows: [{ supplier_id: "s", code: "S-3", name: "المورد", currency: "USD", balance: 150.5, not_due: 10, d0_30: 20.25, d31_60: 30, d61_90: 40, d90_plus: 50.25, items: [] }], totals: [] },
    report_payroll_summary: { from: "2026-09-01", to: "2026-09-30", truncated: false, rows: [{ branch_id: B1, branch_name_ar: "الفرع الرئيسي", employees: 3, basic: 101, absence: 2, late: 3, overtime: 4, allowances: 5, deductions: 6, adjustments: 7, advances: 8, net: 98, paid: 60, outstanding: 38, employer_contributions: 12 }],
      totals: { employees: 4, basic: 201, absence: 22, late: 23, overtime: 24, allowances: 25, deductions: 26, adjustments: 27, advances: 28, net: 178, paid: 160, outstanding: 18, employer_contributions: 32 } },
    customer_statement: { customer: { id: D, code: "C-3", name: "العميل", currency: "SDG" }, from: "2026-10-01", to: "2026-10-30", currency: "SDG", opening_balance: 101, closing_balance: 702, totals: { debit: 903, credit: 302 }, truncated: false, branch_scoped: false,
      rows: [{ entry_id: "e", number: "JV-1", entry_date: "2026-10-05", line_no: 1, source_type: "sales_invoice", description: "فاتورة INV-1", memo: null, debit: 903, credit: 0, balance: 1004 }] },
    supplier_statement: { supplier: { id: D, code: "S-3", name: "المورد", currency: "USD" }, from: "2026-11-01", to: "2026-11-30", currency: "USD", opening_balance: 104.5, closing_balance: 705, totals: { debit: 305, credit: 905.5 }, truncated: false, branch_scoped: false,
      rows: [{ entry_id: "e", number: "JV-2", entry_date: "2026-11-05", line_no: 1, source_type: "purchase_invoice", description: "فاتورة PI-1", memo: null, debit: 0, credit: 905.5, balance: 1010 }] },
    report_stock_valuation: { exact: true, truncated: false, next: null, rows: [{ item_id: "i1", code: "CEM", name_ar: "أسمنت", qty: 294, avg_cost_base: 1104.1667, value: 324625 }], totals: { value: 928025, items: 4, in_transit_value: 26500 } },
  };
});
const HEAD = ["الشركة المحدودة", "The Co", "الرقم الضريبي: TAX-NOW", "السجل التجاري: CR-NOW"];
/** the paper of a report without the minute it was printed at, which it must have */
const printed = async (r: Promise<{ html: string; errors: string[] }>) => {
  const { scope: { "تاريخ الطباعة": at, ...scope }, ...rest } = reportOf(await r);
  expect(at).toMatch(/^\d\d\/\d\d\/\d{4} \d\d:\d\d$/);
  return { ...rest, scope };
};

describe("every report: its header, its days and each figure under its column", () => {
  it.each<[string, () => ReturnType<typeof page>, string, Record<string, string>, string[]]>([
    ["trial-balance", () => accounting("trial-balance"), "ميزان المراجعة", {"الفرع": "كل الفروع (الشركة كلها)", "من": "01/01/2026", "إلى": "30/11/2026", "العملة": "ج.س"},
      ["الكود | الحساب | أول المدة | مدين | دائن | رصيد مدين | رصيد دائن", "1111 | الخزينة | 11.00 | 102.00 | 33.00 | 80.00 | —", "الإجمالي |  | 104.00 | 35.00 | 86.00 | 87.00"]],
    ["income-statement", () => accounting("income-statement"), "قائمة الدخل", {"الفرع": "كل الفروع (الشركة كلها)", "من": "02/01/2026", "إلى": "29/11/2026", "العملة": "ج.س"},
      ["الكود | الحساب | الرصيد", "1111 | الخزينة | 5,001.00"]],
    ["balance-sheet", () => accounting("balance-sheet"), "الميزانية العمومية", {"الفرع": "كل الفروع (الشركة كلها)", "كما في": "28/11/2026", "العملة": "ج.س"},
      ["الكود | الحساب | الرصيد", "1111 | الخزينة | 80.00"]],
    ["cash-movement", () => accounting("cash-movement"), "حركة الخزائن", {"الفرع": "كل الفروع (الشركة كلها)", "من": "01/03/2026", "إلى": "30/03/2026", "العملة": "ج.س"},
      ["الكود | الخزينة | الفرع | أول المدة | داخل | خارج | آخر المدة", "1111 | الخزينة | الفرع الرئيسي | 12.00 | 203.00 | 34.00 | 181.00", "الإجمالي |  | 12.00 | 203.00 | 34.00 | 181.00"]],
    ["tax", () => accounting("tax"), "تقرير الضريبة", {"الفرع": "كل الفروع (الشركة كلها)", "من": "01/04/2026", "إلى": "29/04/2026", "العملة": "ج.س"},
      ["الكود | الحساب | النوع | مدين | دائن | الصافي", "2131 | ضريبة المبيعات | مبيعات | 5.00 | 96.00 | 91.00"]],
    ["fx", () => accounting("fx"), "فروقات العملة", {"الفرع": "كل الفروع (الشركة كلها)", "من": "01/05/2026", "إلى": "30/05/2026", "العملة": "ج.س"},
      ["الكود | الحساب | مدين | دائن | المبلغ", "4211 | أرباح العملة | 7.00 | 78.00 | 71.00"]],
    ["interbranch", () => accounting("interbranch"), "مطابقة الفروع", {"الفرع": "كل الفروع (الشركة كلها)", "كما في": "30/06/2026", "العملة": "ج.س"},
      ["الفرع | الفرع المقابل | له على (مدين) | عليه لـ (دائن)", "الفرع الرئيسي | فرع الخرطوم | 505.00 | —"]],
    ["sales by day", () => page(SalesReports), "تقارير المبيعات — اليوم", {"الفرع": "كل الفروع (الشركة كلها)", "من": "01/07/2026", "إلى": "30/07/2026"},
      ["اليوم | الفواتير | المبيعات | المرتجعات | الصافي", "2026-07-04 | 8 | 4,001 ج.س | 203 ج.س | 3,798 ج.س", "المجموع | 9 | 5,001 ج.س | 302 ج.س | 4,699 ج.س"]],
    ["the profit of the items", () => page(SalesReports, { group: "profit" }), "تقارير المبيعات — ربحية الأصناف", {"الفرع": "كل الفروع (الشركة كلها)", "من": "02/07/2026", "إلى": "29/07/2026", "تنبيه": "ليست كل سطور التقرير على هذه الورقة"},
      ["البند | الكمية | المبيعات | التكلفة | الربح | نسبة الربح", "أسمنت (CEM) | 3.5 | 801 ج.س | 502 ج.س | 298 ج.س | 37.2%", "المجموع |  | 901 ج.س | 602 ج.س | 299 ج.س | "]],
    ["purchases by day", () => page(PurchaseReports), "تقارير المشتريات — اليوم", {"الفرع": "كل الفروع (الشركة كلها)", "من": "01/08/2026", "إلى": "30/08/2026"},
      ["اليوم | الفواتير | المشتريات | المرتجعات | الصافي", "2026-08-04 | 6 | 5,001 ج.س | 303 ج.س | 4,698 ج.س", "الإجمالي | 7 | 6,001 ج.س | 402 ج.س | 5,599 ج.س"]],
    ["what is owed to the suppliers", () => page(PurchaseReports, { group: "aging" }), "تقارير المشتريات — أعمار الموردين", {"الفرع": "كل الفروع (الشركة كلها)", "تنبيه": "ليست كل سطور التقرير على هذه الورقة"},
      ["المورد | علينا | لم يستحق | متأخر حتى 30 يوماً | 31–60 يوماً | 61–90 يوماً | أكثر من 90 يوماً", "المورد | 150.50 $ | 10.00 $ | 20.25 $ | 30.00 $ | 40.00 $ | 50.25 $"]],
    ["the payrolls", () => page(HrReports, { tab: "payroll" }), "تقارير الموارد البشرية — ملخص الرواتب", {"الفرع": "كل الفروع (الشركة كلها)", "من": "01/09/2026", "إلى": "30/09/2026", "التجميع حسب": "الفرع"},
      ["الفرع | الموظفون | الأساسي | الغياب | التأخير | الإضافي | البدلات | الاستقطاعات | التعديلات | السلف | الصافي | المصروف | الباقي | حصة صاحب العمل", "الفرع الرئيسي | 3 | 101 ج.س | 2 ج.س | 3 ج.س | 4 ج.س | 5 ج.س | 6 ج.س | 7 ج.س | 8 ج.س | 98 ج.س | 60 ج.س | 38 ج.س | 12 ج.س", "الإجمالي | 4 | 201 ج.س | 22 ج.س | 23 ج.س | 24 ج.س | 25 ج.س | 26 ج.س | 27 ج.س | 28 ج.س | 178 ج.س | 160 ج.س | 18 ج.س | 32 ج.س"]],
    ["the value of the stock", () => route(StockReport, { companyId: C, report: "valuation" }), "تقييم المخزون بالتكلفة", {"الفرع": "كل الفروع (الشركة كلها)"},
      ["الصنف | الكمية | متوسط التكلفة | القيمة", "أسمنت CEM | 294 | SDG1,104.1667 | SDG324,625.00", "4 أصناف |  |  | SDG928,025.00"]],
  ])("%s", async (_n, draw, title, scope, rows) => {
    expect(await printed(draw())).toEqual({ company: HEAD, title, scope, boxes: [], rows: [rows] });
  });
  it("a statement is a document of one party: its data and his in two facing boxes", async () => {
    const at = expect.stringMatching(/^تاريخ الطباعة: \d\d\/\d\d\/\d{4} \d\d:\d\d$/);
    expect(reportOf(await page(CustomerStatement))).toEqual({ company: HEAD, title: "كشف حساب العميل", scope: {},
      boxes: [["بيانات الكشف", "الفرع: كل الفروع (الشركة كلها)", "الفترة: 01/10/2026 — 30/10/2026", "العملة: ج.س", at],
        ["بيانات العميل", "العميل: العميل", "الرمز: C-3", "الهاتف: 0922"]],
      rows: [["التاريخ | المستند | البيان | عليه | له | الرصيد", " | رصيد أول المدة |  |  |  | 101 ج.س", "05/10/2026 | فاتورة JV-1 | فاتورة INV-1 | 903 ج.س |  | 1,004 ج.س", " | الرصيد الختامي |  | 903 ج.س | 302 ج.س | 702 ج.س"]] });
    expect(reportOf(await page(SupplierStatement))).toEqual({ company: HEAD, title: "كشف حساب المورد", scope: {},
      boxes: [["بيانات الكشف", "الفرع: كل الفروع (الشركة كلها)", "الفترة: 01/11/2026 — 30/11/2026", "العملة: $", at], ["بيانات المورد", "المورد: المورد", "الرمز: S-3", "الرقم الضريبي: TAX-S", "الهاتف: 0933"]],
      rows: [["التاريخ | البيان | له | سُدّد / أُرجع | الرصيد", "05/11/2026 | فاتورة PI-1 · JV-2 | 905.50 $ |  | 1,010.00 $"]] });
  });
  it("the ledger of one account", async () => {
    const p = await printed(accounting("general-ledger", { account: ACCOUNT }));
    expect(p).toMatchObject({ company: HEAD, title: "دفتر الأستاذ", scope: { "من": "01/02/2026", "إلى": "27/02/2026" } });
    expect(p.scope).not.toHaveProperty("تنبيه");
    expect(p.rows.flat().find((r) => r.includes("JV-5"))).toMatch(/102\.00 .*113\.00/);
  });
  it("a warning's amount is written as the amounts of the page are, so the paper gives it the paper's form", async () => {
    expect((await accounting("trial-balance")).html).toMatch(/data-testid="opening-warning">[^<]*<bdi class="mz-amount" dir="ltr"><span class="mz-amount__cur" data-cur="SDG">SDG<\/span>250\.00<\/bdi>/);
  });
});

/** «فواتير / مدفوعات»: two amounts beside a pair of words. Each is a run of its own and the slash stands outside both, so they follow the words. */
const pairOf = (html: string, label: string) => {
  const cell = html.slice(html.indexOf(label)); // from the label on
  return /<span class="mz-pair"><bdi dir="ltr">([^<]*)<\/bdi> \/ <bdi dir="ltr">([^<]*)<\/bdi><\/span>/.exec(cell)?.slice(1) ?? null;
};
it("the supplier's statement: the invoices' amount first and the payments' second, as the words beside them, in both languages", async () => {
  expect(pairOf((await page(SupplierStatement)).html, "فواتير / مدفوعات")).toEqual(["905.50 $", "305.00 $"]);
  at.locale = "en";
  expect(pairOf((await page(SupplierStatement)).html, "Invoices / payments")).toEqual(["905.50 USD", "305.00 USD"]);
});
it("nowhere in the app do two values joined by a slash share one left-to-right run", () => {
  const files = readdirSync("src", { recursive: true, encoding: "utf8" }).filter((f) => f.endsWith(".tsx") && !f.includes("__tests__"));
  const found = files.flatMap((f) => readFileSync(`src/${f}`, "utf8").split("\n").flatMap((l, i) => {
    const run = [...l.matchAll(/dir="ltr"[^>]*>(.*?)<\/(?:bdi|span|td|dd)>/g)].map((m) => m[1]).concat(/kind: "num".*?cell: (.*)/.exec(l)?.[1] ?? []);
    return run.some((r) => /\} \/ \$?\{/.test(r)) ? [`${f}:${i + 1}`] : [];
  }));
  expect(found).toEqual([]);
});

describe("a report says what is not on it", () => {
  it("a long ledger: the first page of it, and any page after, says that not every line is here", async () => {
    (db.rpc.report_general_ledger as { next: unknown }).next = { entry_date: "2026-02-04", number: "JV-6", line_no: 1 };
    expect((await printed(accounting("general-ledger", { account: ACCOUNT }))).scope).toMatchObject({ "تنبيه": "ليست كل سطور التقرير على هذه الورقة" });
    (db.rpc.report_general_ledger as { next: unknown }).next = null;
    expect((await printed(accounting("general-ledger", { account: ACCOUNT, after_date: "2026-02-04", after_number: "JV-6", after_line: "1" }))).scope).toHaveProperty("تنبيه");
  });
  it.each<[string, () => ReturnType<typeof page>]>([
    ["accounting", () => accounting("trial-balance")], ["sales", () => page(SalesReports)], ["purchases", () => page(PurchaseReports)], ["payroll", () => page(HrReports, { tab: "payroll" })],
  ])("%s: the branch of a member of one, all of his and never the whole company, or the one chosen", async (_n, draw) => {
    limited([B2]);
    expect((await printed(draw())).scope["الفرع"]).toBe("فرع الخرطوم");
    at.shell = { ...sampleShell, can, allBranches: false };
    expect((await printed(draw())).scope["الفرع"]).toBe("كل فروع المستخدم، لا الشركة كلها");
  });
  it("a branch chosen in the shell", async () => {
    for (const Page of [SalesReports, PurchaseReports]) expect((await printed(page(Page, { branch: B1 }))).scope["الفرع"]).toBe("الفرع الرئيسي");
  });
  it.each([["customer", CustomerStatement, "customer_statement", "يظهر هنا ما يخص فروعك فقط، فالرصيد الختامي ليس كل حساب العميل."], ["supplier", SupplierStatement, "supplier_statement", "يظهر هنا ما يخص فروعك فقط."]] as const)(
    "a %s's statement of a part of the branches says so beside its balance, and in its head", async (_n, Page, rpc, words) => {
      Object.assign(db.rpc[rpc] as object, { branch_scoped: true, truncated: true });
      const r = await page(Page);
      expect(text(r.html)).toContain(words);
      expect(reportOf(r).boxes[0]).toEqual(expect.arrayContaining(["الفرع: كل فروع المستخدم، لا الشركة كلها", "تنبيه: ليست كل سطور التقرير على هذه الورقة"]));
    });
});

it("in English: the code of the currency on the same figures", async () => {
  at.locale = "en";
  expect(reportOf(await page(SalesReports)).rows[0].at(-1)).toBe("Total | 9 | 5,001 SDG | 302 SDG | 4,699 SDG");
  expect(reportOf(await page(SupplierStatement)).rows[0][1]).toContain("905.50 USD");
});
