import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("./paper")).mocks.shell);

import InvoicePage from "@/app/(app)/[companyId]/purchases/invoices/[id]/page";
import ReturnPage from "@/app/(app)/[companyId]/purchases/returns/[id]/page";
import PaymentPage from "@/app/(app)/[companyId]/purchases/payments/[id]/page";
import OrderPage from "@/app/(app)/[companyId]/purchases/orders/[id]/page";
import RunPage from "@/app/(app)/[companyId]/hr/payroll/[id]/page";
import JournalPage from "@/app/(app)/[companyId]/accounting/journals/[id]/page";
import { sampleShell } from "@/app/design/sample";
import { at, db, paperOf, reads, reset, route, text } from "./paper";

// The office documents, from the rows of the database through the page to the sheet: purchase invoice, return, payment and order, payroll run,
// journal entry. Every row holds other values, the live company and supplier are others than the ones the document kept, and a read that fails
// stops the page: a paper with a part missing never comes out.
const C = "33333333-3333-4333-8333-333333333333", D = "aaaaaaaa-0000-4000-8000-00000000000d";
const [B1, B2] = sampleShell.branches.map((b) => b.id);
/** the issuing branch, as its share link prints it: its name, its address with its city, its phone */
const BRANCH = "الفرع: الفرع الرئيسي شارع النيل، كسلا 0922 2";
const SELLER = { v: 1, name: "الشركة يوم الإصدار", tax_number: "TAX-THEN", commercial_registration: "CR-THEN" };
const SUPPLIER = { v: 1, kind: "supplier", code: "S-1", name: "المورد يوم الإصدار", tax_number: "SUP-THEN", commercial_registration: "SCR-THEN" };
const can = { ...sampleShell.can, purchaseInvoice: true, purchaseOrder: true, purchaseReturn: true, purchasePayment: true, suppliersManage: true, hrPayrollView: true, hrPayrollPrepare: true, hrPayrollPost: true, journal: true, reports: true };
const open = (Page: unknown, query = {}) => route(Page, { companyId: C, id: D }, query);

beforeEach(() => {
  reset();
  at.shell = { ...sampleShell, can };
  db.tables = {
    companies: [{ id: C, name: "الشركة اليوم", legal_name: null, name_en: null, tax_number: "TAX-NOW", commercial_registration: "CR-NOW", address: "شارع 9", city: null, country: null, phone: null, email: null, logo_path: null, timezone: "Africa/Khartoum" }],
    branches: [{ id: B1, company_id: C, name_ar: "الفرع الرئيسي", name_en: "Main branch", address: "شارع النيل", city: "كسلا", phone: "0922 2" }],
    suppliers: [{ id: "s1", name: "المورد اليوم", tax_number: "SUP-NOW", commercial_registration: null, is_active: true, payment_terms_days: 30, phone: "0911" }],
    items: [{ id: "i1", code: "CEM", name_ar: "أسمنت", track_batches: false }, { id: "i2", code: "REB", name_ar: "حديد", track_batches: true }],
    units: [{ id: "u1", name_ar: "كيس" }, { id: "u2", name_ar: "طن" }],
    warehouses: [{ id: "w1", name_ar: "المخزن الكبير", is_active: true, branch_id: B1 }],
    cash_accounts: [{ id: "x1", name: "الخزينة", kind: "cash", currency: "SDG", branch_id: B1, is_active: true }, { id: "x2", name: "بنك الخرطوم", kind: "bank", currency: "SDG", branch_id: B1, is_active: false }],
    purchase_orders: [{ id: D, number: "PO-9", status: "sent", source: "manual", supplier_id: "s1", order_date: "2026-12-05", expected_date: "2026-12-20", currency: "SDG", warehouse_id: "w1", branch_id: B1, notes: "ملاحظة الأمر", close_reason: null, party_snapshot: SUPPLIER, seller_snapshot: SELLER }],
    purchase_order_lines: [{ id: "ol", order_id: D, line_no: 1, item_id: "i1", unit_id: "u1", qty: 41, factor: 1, unit_cost: 8123, received_qty: 7, note: null }],
    purchase_invoices: [{ id: D, number: "PI-9", status: "posted", supplier_id: "s1", party_snapshot: SUPPLIER, supplier_invoice_no: "SUP-77", invoice_date: "2026-12-01", due_date: "2026-12-31", currency: "SDG", total: 5102, balance_due: 4006, created_at: "2026-12-01T08:00:00Z",
      branch_id: B1, warehouse_id: "w1", order_id: D, exchange_rate: null, notes: "ملاحظة الفاتورة", subtotal: 5001, discount_total: 602, tax_total: 703, extra_costs_total: 314, supplier_extra_amount: 208, paid_amount: 1304, total_base: 5102, cancel_reason: null, created_by: null, updated_at: null, draft_payments: null }],
    purchase_invoice_lines: [{ id: "l1", invoice_id: D, line_no: 1, item_id: "i1", unit_id: "u1", qty: 3, factor: 1, base_qty: 3, unit_cost: 111.5, discount: 0.05, tax_id: "t", gross: 334.5, discount_amount: 21, net: 313, tax_amount: 31, line_total: 344, batch_no: null, expiry_date: null, batch_id: null, order_line_id: null, unit_cost_base: 777, allocated_extra_cost_base: 9, note: null },
      { id: "l2", invoice_id: D, line_no: 2, item_id: "i2", unit_id: "u2", qty: 1.5, factor: 1, base_qty: 1.5, unit_cost: 2222, discount: 0, tax_id: "t", gross: 3333, discount_amount: 0, net: 3333, tax_amount: 42, line_total: 3375.01, batch_no: "B-6", expiry_date: "2028-02-03", batch_id: "b1", order_line_id: null, unit_cost_base: 888, allocated_extra_cost_base: 9, note: null }],
    purchase_invoice_extra_costs: [{ invoice_id: D, line_no: 1, description: "نقل", amount: 106, paid_by: "cash", cash_account_id: "x1", account_id: "a" }, { invoice_id: D, line_no: 2, description: "تخليص", amount: 208, paid_by: "supplier", cash_account_id: null, account_id: "a" }],
    document_payments: [{ document_id: D, document_type: "purchase_invoice", line_no: 1, method: "bank", cash_account_id: "x2", currency: "SDG", amount: 1304, reference: "TRX-1" }],
    purchase_return_lines: [{ return_id: D, original_line_id: "l1", line_no: 1, item_id: "i2", unit_id: "u2", qty: 2, base_qty: 2, unit_cost: 451, tax_amount: 52, line_total: 954, batch_id: "b1" }],
    purchase_returns: [{ id: D, number: "PR-9", kind: "goods", supplier_id: "s1", party_snapshot: SUPPLIER, original_invoice_id: D, return_date: "2026-12-10", currency: "SDG", total: 954, supplier_ref: "CN-3", notes: "ممزق", warehouse_id: "w1", branch_id: B1, subtotal: 912, discount_total: 10, tax_total: 52, inventory_amount: 1, cogs_amount: 2 }],
    batches: [{ id: "b1", batch_no: "B-6" }],
    vouchers: [{ id: D, number: "PAY-9", type: "payment", party_type: "supplier", status: "posted", party_id: "s1", party_snapshot: SUPPLIER, seller_snapshot: SELLER, voucher_date: "2026-12-12", currency: "SDG", amount: 1501, discount_amount: 26, reference: "TRX-5", attachment_path: null, notes: "دفعة أولى", exchange_rate: null, cash_account_id: "x2", branch_id: B1, cancel_reason: null }],
    voucher_allocations: [{ voucher_id: D, document_type: "purchase_invoice", document_id: D, amount: 1203 }, { voucher_id: D, document_type: "supplier_opening", document_id: "o", amount: 324 }],
    payroll_runs: [{ id: D, number: "RUN-9", month: "2026-12-01", branch_id: null, kind: "regular", corrects_run_id: null, status: "approved", exchange_rate: null, reason: "سبب المسير", cancel_reason: null, approved_at: "2026-12-28T10:00:00Z", created_at: "x", seller_snapshot: SELLER }],
    payroll_lines: [["p1", "e1", B1, 6001, 813, 124, 32, 201, 152, 505, 46, 6150, 6150], ["p2", "e2", B2, 4002, 71, 22, 13, 54, 35, 106, 7, 3920, 1000]].map(([id, employee_id, branch_id, basic, allowances, deductions, late, absence, overtime, advances, adjustments, net, paid_amount]) => (
      { id, run_id: D, employee_id, branch_id, salary_currency: "SDG", salary_basic: 1, days_served: 29, absent_days: 1, late_minutes: 2, overtime_hours: 3, basic, allowances, deductions, employer_contributions: 9999, absence, late, overtime, advances, adjustments, net, paid_amount, components: [] })),
    employees: [{ id: "e1", code: "E-1", full_name: "سارة", phone: null }, { id: "e2", code: "E-2", full_name: "عمر", phone: null }],
    payroll_adjustments: [],
    accounts: [{ id: "a1", code: "5221", name_ar: "الإيجارات", name_en: null, type: "expense", is_group: false, is_active: true, parent_id: null }, { id: "a2", code: "1121", name_ar: "البنك", name_en: null, type: "asset", is_group: false, is_active: true, parent_id: null }],
    journal_entries: [{ id: D, number: "JV-9", entry_date: "2026-12-09", status: "posted", source_type: "manual", description: "إيجار ديسمبر", branch_id: B1, reversal_of: null, draft_lines: null, updated_at: null }],
    journal_lines: [{ entry_id: D, account_id: "a1", branch_id: B1, counterparty_branch_id: null, debit: 645.5, credit: 0, currency: "SDG", amount_currency: null, memo: "إيجار", line_no: 1 }, { entry_id: D, account_id: "a2", branch_id: B1, counterparty_branch_id: null, debit: 0, credit: 645.5, currency: "SDG", amount_currency: null, memo: null, line_no: 2 }],
  };
  // report_ap_aging: the supplier's open items as private.supplier_open_items gives them
  db.rpc.report_ap_aging = { branch_scoped: false, truncated: false, rows: [{ supplier_id: "s1", items: [{ kind: "invoice", invoice_id: "another", owed: 11, open: 11 }, { kind: "invoice", invoice_id: D, owed: 2905, open: 3000 }] }] };
});
const paper = async (Page: unknown) => paperOf(await open(Page));
const first = (table: string) => db.tables[table][0];

describe("the whole paper, field by field", () => {
  it("a purchase invoice", async () => {
    expect(await paper(InvoicePage)).toEqual({
      company: ["الشركة اليوم", "الرقم الضريبي: TAX-NOW", "السجل التجاري: CR-NOW", "شارع 9"],
      title: "فاتورة مشتريات PI-9",
      boxes: [
        ["بيانات الفاتورة", "الرقم: PI-9", "تاريخ الفاتورة: 01/12/2026", "تاريخ الاستحقاق: 31/12/2026", "رقم فاتورة المورد: SUP-77", "أمر الشراء: PO-9", "العملة: ج.س", "المخزن المستلم: المخزن الكبير", BRANCH, "الحالة: معتمدة"],
        ["بيانات المورد", "المورد: المورد يوم الإصدار", "الرقم الضريبي: SUP-THEN", "السجل التجاري: SCR-THEN"],
      ],
      status: "معتمدة",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"الأصناف": ["# | الصنف | الكمية | سعر الشراء (ج.س) | الخصم % | الضريبة | الإجمالي", "1 | أسمنت | 3 كيس | 111.50 ج.س | 5% | 31 ج.س | 344 ج.س", "2 | حديد · تشغيلة B-6 · تنتهي 03/02/2028 | 1.5 طن | 2,222 ج.س | — | 42 ج.س | 3,375.01 ج.س"], "مصاريف النقل والتخليص": ["البيان | من دفعها | المبلغ (جنيه)", "نقل | دفعناها من صندوق · الخزينة | 106 ج.س", "تخليص | تُضاف على المورد | 208 ج.س"], "الدفع": ["الصندوق أو البنك | رقم العملية | المدفوع (ج.س)", "بنك الخرطوم | TRX-1 | 1,304 ج.س"]},
      totals: {"المجموع": "5,001 ج.س", "الخصم": "602 ج.س", "الضريبة": "703 ج.س", "الإجمالي": "5,102 ج.س", "المدفوع عند التسجيل": "1,304 ج.س", "مصاريف أُضيفت لحساب المورد": "208 ج.س", "سُدّد أو خُصم بعد التسجيل": "1,101 ج.س", "باقٍ للمورد الآن": "2,905 ج.س", "مصاريف النقل والتخليص": "314 ج.س"},
      words: ["المبلغ كتابةً: فقط خمسة آلاف ومائة جنيه سوداني وجنيهان لا غير"],
      notes: ["ملاحظات ملاحظة الفاتورة"],
      trail: [],
      signs: ["أعدّه", "اعتمده"],
    });
  });
  it("a purchase return", async () => {
    expect(await paper(ReturnPage)).toEqual({
      company: ["الشركة اليوم", "الرقم الضريبي: TAX-NOW", "السجل التجاري: CR-NOW", "شارع 9"],
      title: "مرتجع مشتريات PR-9",
      boxes: [
        ["بيانات المرتجع", "الرقم: PR-9", "التاريخ: 10/12/2026", "الفاتورة: PI-9", "رقم إشعار المورد: CN-3", "العملة: ج.س", "المخزن: المخزن الكبير", BRANCH, "الحالة: مسجّل"],
        ["بيانات المورد", "المورد: المورد يوم الإصدار", "الرقم الضريبي: SUP-THEN", "السجل التجاري: SCR-THEN"],
      ],
      status: "مسجّل",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"الأصناف": ["# | الصنف | الكمية المرتجعة | السعر | الضريبة | القيمة", "1 | حديد · التشغيلة B-6 | 2 طن | 451 ج.س | 52 ج.س | 954 ج.س"]},
      totals: {"المجموع": "912 ج.س", "الخصم": "10 ج.س", "الضريبة": "52 ج.س", "الإجمالي": "954 ج.س"},
      words: ["المبلغ كتابةً: فقط تسعمائة وأربعة وخمسون جنيهاً سودانياً لا غير"],
      notes: ["السبب ممزق"],
      trail: [],
      signs: ["المسلِّم", "المورد"],
    });
  });
  it("a supplier payment", async () => {
    expect(await paper(PaymentPage)).toEqual({
      company: ["الشركة يوم الإصدار", "الرقم الضريبي: TAX-THEN", "السجل التجاري: CR-THEN"],
      title: "سند صرف PAY-9",
      boxes: [
        ["بيانات السند", "الرقم: PAY-9", "التاريخ: 12/12/2026", "رقم العملية: TRX-5", BRANCH, "الحالة: معتمدة"],
        ["بيانات المستفيد", "المورد: المورد يوم الإصدار", "الرقم الضريبي: SUP-THEN", "السجل التجاري: SCR-THEN", "الصندوق أو البنك: بنك الخرطوم"],
      ],
      status: "معتمدة",
      mark: null,
      notice: null,
      amount: "1,501 ج.س",
      facts: {"خصم مكتسب": "26 ج.س"},
      tables: {"ما سدّده": ["# | المستند | المبلغ", "1 | PI-9 | 1,203 ج.س", "2 | رصيد افتتاحي | 324 ج.س"]},
      totals: {},
      words: ["المبلغ كتابةً: فقط ألف وخمسمائة جنيه سوداني وجنيه واحد لا غير"],
      notes: ["ملاحظات دفعة أولى"],
      trail: [],
      signs: ["أمين الصندوق", "المحاسب", "المستلم"],
    });
  });
  it("a purchase order (no price)", async () => {
    expect(await paper(OrderPage)).toEqual({
      company: ["الشركة يوم الإصدار", "الرقم الضريبي: TAX-THEN", "السجل التجاري: CR-THEN"],
      title: "أمر شراء PO-9",
      boxes: [
        ["بيانات أمر الشراء", "الرقم: PO-9", "التاريخ: 05/12/2026", "التسليم المتوقع: 20/12/2026", "المخزن المستلم: المخزن الكبير", BRANCH, "الحالة: أُرسل"],
        ["بيانات المورد", "المورد: المورد يوم الإصدار", "الرقم الضريبي: SUP-THEN", "السجل التجاري: SCR-THEN", "الهاتف: 0911"],
      ],
      status: "أُرسل",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"الأصناف": ["# | الصنف | الكمية | المستلم", "1 | أسمنت | 41 كيس | 7"]},
      totals: {},
      words: [],
      notes: ["ملاحظة للمورد ملاحظة الأمر"],
      trail: [],
      signs: ["أعدّه", "اعتمده", "المورد"],
    });
  });
  it("a payroll run", async () => {
    expect(await paper(RunPage)).toEqual({
      company: ["الشركة يوم الإصدار", "الرقم الضريبي: TAX-THEN", "السجل التجاري: CR-THEN"],
      title: "مسير رواتب RUN-9",
      boxes: [
        ["بيانات المسير", "الرقم: RUN-9", "الفرع: كل الفروع", "العملة: ج.س", "الحالة: معتمد"],
        ["وصف المسير", "الشهر: 2026-12", "النوع: مسير الشهر", "السبب: سبب المسير"],
      ],
      status: "معتمد",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"سطور المسير": ["# | الموظف | الفرع | أيام العمل | الأساسي | إضافي وبدلات | غياب وتأخير واستقطاعات | تعديلات | أقساط السلف | الصافي | المصروف", "1 | سارة (E-1) | الفرع الرئيسي | 29 | 6,001 ج.س | 965 ج.س | 357 ج.س | 46 ج.س | 505 ج.س | 6,150 ج.س | 6,150 ج.س", "2 | عمر (E-2) | فرع الخرطوم | 29 | 4,002 ج.س | 106 ج.س | 89 ج.س | 7 ج.س | 106 ج.س | 3,920 ج.س | 1,000 ج.س", " | الإجمالي |  |  | 10,003 ج.س | 1,071 ج.س | 446 ج.س | 53 ج.س | 611 ج.س | 10,070 ج.س | 7,150 ج.س"]},
      totals: {},
      words: [],
      notes: [],
      trail: ["معتمد 28/12/2026 12:00"],
      signs: ["أعدّه", "المحاسب", "اعتمده"],
    });
  });
  it("a journal entry", async () => {
    expect(await paper(JournalPage)).toEqual({
      company: ["الشركة اليوم", "الرقم الضريبي: TAX-NOW", "السجل التجاري: CR-NOW", "شارع 9"],
      title: "قيد يومية JV-9",
      boxes: [
        ["بيانات القيد", "الرقم: JV-9", "التاريخ: 09/12/2026", "الفرع: الفرع الرئيسي", "العملة: ج.س", "الحالة: مرحّل"],
        ["وصف القيد", "المصدر: يدوي", "البيان: إيجار ديسمبر"],
      ],
      status: "مرحّل",
      mark: null,
      notice: null,
      amount: null,
      facts: {},
      tables: {"قيد يومية": ["# | الحساب | ملاحظة السطر | مدين | دائن", "1 | 5221 الإيجارات | إيجار | 645.50 | ", "2 | 1121 البنك |  |  | 645.50", " | المجموع |  | 645.50 | 645.50"]},
      totals: {},
      words: [],
      notes: [],
      trail: [],
      signs: ["أعدّه", "راجعه", "اعتمده"],
    });
  });
});

describe("the seller and the party: as the document kept them", () => {
  it("an order, a payment and a payroll run without a snapshot print the company of today", async () => {
    for (const [Page, table] of [[OrderPage, "purchase_orders"], [PaymentPage, "vouchers"], [RunPage, "payroll_runs"]] as const) {
      first(table).seller_snapshot = null;
      expect((await paper(Page)).company, table).toEqual(expect.arrayContaining(["الشركة اليوم", "الرقم الضريبي: TAX-NOW"]));
    }
  });
  it("a purchase invoice, a return and a journal keep no seller: the company of today (accepted by the owner, 2026-12-23)", async () => {
    for (const Page of [InvoicePage, ReturnPage, JournalPage]) expect((await paper(Page)).company[0]).toBe("الشركة اليوم");
  });
});

describe("the two boxes of the head", () => {
  it("an entry with nothing but its source has one box, across the page: no row stands alone", async () => {
    first("journal_entries").description = null;
    const r = await open(JournalPage);
    expect(paperOf(r).boxes).toEqual([["بيانات القيد", "الرقم: JV-9", "التاريخ: 09/12/2026", "الفرع: الفرع الرئيسي", "العملة: ج.س", "المصدر: يدوي", "الحالة: مرحّل"]]);
    expect(r.html).toContain("mz-pd__boxes--one");
  });
  it("a value that is not set has no row, and never a dash", async () => {
    Object.assign(first("purchase_invoices"), { party_snapshot: { v: 1, name: "المورد", tax_number: null, commercial_registration: " " }, due_date: null, supplier_invoice_no: null, order_id: null });
    Object.assign(first("suppliers"), { payment_terms_days: null });
    const p = await paper(InvoicePage);
    expect(p.boxes[1]).toEqual(["بيانات المورد", "المورد: المورد"]);
    expect(p.boxes[0].join()).not.toMatch(/—|SUP-77|أمر الشراء/);
  });
  it("a payment in dollars gives its rate; one with no reference has no such row", async () => {
    Object.assign(first("vouchers"), { currency: "USD", exchange_rate: 3456, reference: null });
    expect((await paper(PaymentPage)).boxes[0]).toEqual(["بيانات السند", "الرقم: PAY-9", "التاريخ: 12/12/2026", "سعر الصرف: 3456", BRANCH, "الحالة: معتمدة"]);
  });
  it("a correction names the run it corrects beside what it is", async () => {
    Object.assign(first("payroll_runs"), { kind: "correction", corrects_run_id: "r0" });
    db.tables.payroll_runs.push({ id: "r0", number: "RUN-7" });
    expect((await paper(RunPage)).boxes[1]).toEqual(["وصف المسير", "الشهر: 2026-12", expect.stringMatching(/^النوع: /), expect.stringMatching(/: RUN-7$/), "السبب: سبب المسير"]);
  });
});

describe("a document that is not in force says so", () => {
  it.each([
    ["a draft purchase invoice", InvoicePage, "purchase_invoices", { status: "draft", number: null }, "مسودة", null],
    ["a cancelled purchase invoice", InvoicePage, "purchase_invoices", { status: "cancelled", cancel_reason: "مكررة" }, "ملغاة", "مكررة"],
    ["a cancelled payment", PaymentPage, "vouchers", { status: "cancelled", cancel_reason: "خطأ" }, "ملغاة", "خطأ"],
    ["a draft order", OrderPage, "purchase_orders", { status: "draft" }, "مسودة", null],
    ["a cancelled order", OrderPage, "purchase_orders", { status: "cancelled" }, "ملغاة", null],
    ["a draft payroll run", RunPage, "payroll_runs", { status: "draft" }, "مسودة", null],
    ["a cancelled payroll run", RunPage, "payroll_runs", { status: "cancelled", cancel_reason: "شهر خاطئ" }, "ملغى", "شهر خاطئ"],
    ["a reversed journal", JournalPage, "journal_entries", { status: "reversed" }, "معكوس", null],
  ] as const)("%s", async (_n, Page, table, over, word, notice) => {
    Object.assign(first(table), over);
    const p = await paper(Page);
    expect([p.status, p.mark]).toEqual([word, word]);
    if (notice) expect(p.notice).toContain(notice);
  });
});

describe("what is still owed to the supplier (C1)", () => {
  // what the invoice asks for its figures; its stock slips are another read, under the page (T011: slip-paper.test.tsx)
  const askedForFigures = () => db.asked.filter((a) => a.name !== "report_stock_slips");
  // the answers of report_ap_aging after each step, as the real function gave them for an invoice of 1,000 (balance_due stays 1,000)
  const step = (owed: number | null, open = owed) => { db.rpc.report_ap_aging = { branch_scoped: false, rows: owed === null ? [] : [{ supplier_id: "s1", items: [{ kind: "invoice", invoice_id: D, owed, open }] }] }; };
  const owes = async () => { const r = await open(InvoicePage); return { paper: paperOf(r).totals["باقٍ للمورد الآن"], since: paperOf(r).totals["سُدّد أو خُصم بعد التسجيل"], screen: text(/data-testid="pinv-owed"[^>]*>(.*?)</.exec(r.html)![1]) }; };
  beforeEach(() => { Object.assign(first("purchase_invoices"), { subtotal: 1000, discount_total: 0, tax_total: 0, total: 1000, paid_amount: 0, supplier_extra_amount: 0, balance_due: 1000 }); });
  it.each([
    ["nothing since the post", 1000, 1000, "1,000 ج.س", undefined],
    ["a payment of 250", 750, 750, "750 ج.س", "250 ج.س"],
    ["a return of 300", 700, 1000, "700 ج.س", "300 ج.س"],
    ["both", 450, 750, "450 ج.س", "550 ج.س"],
    ["the payment cancelled, the return stays", 700, 1000, "700 ج.س", "300 ج.س"],
    ["paid in full: no longer among the open items", null, null, "0 ج.س", "1,000 ج.س"],
  ] as const)("%s", async (_n, owed, left, paper, since) => {
    step(owed, left);
    expect(await owes()).toEqual({ paper, since, screen: paper });
    expect(askedForFigures()).toEqual([{ name: "report_ap_aging", args: { p_company_id: C, p_filters: { supplier_id: "s1" } } }]);
  });
  it("in dollars", async () => {
    Object.assign(first("purchase_invoices"), { currency: "USD", exchange_rate: 3500, total_base: 3500000 });
    step(100.5);
    const p = await paper(InvoicePage);
    expect(p.totals).toMatchObject({ "الإجمالي": "1,000.00 $", "سُدّد أو خُصم بعد التسجيل": "899.50 $", "باقٍ للمورد الآن": "100.50 $" });
    expect(p.boxes[0]).toEqual(["بيانات الفاتورة", "الرقم: PI-9", "تاريخ الفاتورة: 01/12/2026", "تاريخ الاستحقاق: 31/12/2026", "رقم فاتورة المورد: SUP-77", "أمر الشراء: PO-9", "العملة: $",
      "سعر الصرف: 3500", "المخزن المستلم: المخزن الكبير", BRANCH, "الحالة: معتمدة"]);
    expect(p.totals["الإجمالي بالجنيه"]).toBe("3,500,000 ج.س");
  });
  it("a member who may not know it, or does not cover every branch: no such line, and the screen says who sees it", async () => {
    for (const answer of [{ branch_scoped: true, rows: [] }, new Error("INSUFFICIENT_PERMISSION")]) {
      db.rpc.report_ap_aging = answer;
      const r = await open(InvoicePage);
      expect(Object.keys(paperOf(r).totals)).toEqual(["المجموع", "الإجمالي", "مصاريف النقل والتخليص"]);
      expect(text(r.html)).toContain("يظهر لمن يطّلع على مستحقات الموردين في كل الفروع.");
    }
  });
  it("the read failed or was refused for now: the invoice opens and prints, and says so in place of the figure", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    db.tables.purchase_return_lines = [];
    const known = await paper(InvoicePage);
    // refused, failed, empty, and a call that throws (the connection is gone)
    for (const answer of [new Error("RATE_LIMITED"), new Error("boom"), null, () => { throw new Error("fetch failed"); }]) {
      db.rpc.report_ap_aging = answer; db.asked = [];
      const r = await open(InvoicePage);
      const p = paperOf(r);
      expect(p.totals["باقٍ للمورد الآن"]).toBe("تعذّر حساب المتبقي الآن");
      expect(p.totals).not.toHaveProperty("سُدّد أو خُصم بعد التسجيل");
      expect({ ...p, totals: 0 }, "the rest of the paper stands").toEqual({ ...known, totals: 0 });
      expect(text(/data-testid="pinv-owed">(.*?)<\/span>/.exec(r.html)![1])).toBe("تعذّر حساب المتبقي الآن");
      expect(text(r.html)).toContain("حدّث الصفحة بعد دقيقة.");
      expect(r.html).toContain("/purchases/payments/new?supplier=s1");
      expect(askedForFigures(), "asked once in one opening").toHaveLength(1);
    }
  });
  it("a return set against an older debt: a line says where it went, only when this invoice did not fall by it", async () => {
    const LINE = "المرتجع يُخصم من أقدم دين للمورد أولاً.";
    const says = async () => { const r = await open(InvoicePage); return [paperOf(r).notes.join().includes(LINE), text(r.html.replace(/<article class="mz-pd .*<\/article>/, "")).includes(LINE)]; };
    first("purchase_invoice_lines").line_total = 600; // 3 bags; 2 came back: 400
    step(1000);
    expect(await says()).toEqual([true, true]);
    step(700); // something was taken off, less than the goods
    expect(await says()).toEqual([true, true]);
    step(600);
    expect(await says(), "taken off this one").toEqual([false, false]);
    step(null);
    expect(await says(), "nothing is left").toEqual([false, false]);
    db.tables.purchase_return_lines = [];
    step(1000);
    expect(await says(), "no return").toEqual([false, false]);
  });
  it("a draft or a cancelled invoice owes nothing yet: no such line, and nothing is asked", async () => {
    for (const status of ["draft", "cancelled"]) {
      first("purchase_invoices").status = status;
      expect((await paper(InvoicePage)).totals).not.toHaveProperty("باقٍ للمورد الآن");
    }
    expect(askedForFigures()).toEqual([]);
  });
});

describe("a part of a document is not signed as the whole (C2)", () => {
  const limited = (ids: string[]) => { at.shell = { ...sampleShell, can, allBranches: false, branches: sampleShell.branches.filter((b) => ids.includes(b.id)) }; };
  it("a run of every branch, printed by a member of one: his branch, the total of these lines, and no signature", async () => {
    limited([B1]);
    db.tables.payroll_lines = db.tables.payroll_lines.filter((l) => l.branch_id === B1); // what RLS leaves him
    const p = await paper(RunPage);
    expect(p.boxes[0][2]).toBe("الفرع: الفرع الرئيسي");
    expect(p.tables["سطور المسير"].at(-1)).toMatch(/^ \| إجمالي هذه السطور \| .* \| 6,150 ج\.س \| 6,150 ج\.س$/);
    expect(p.notes[0]).toBe("تنبيه هذا إجمالي الفرع الرئيسي وحده، لا إجمالي المسير: قد يضم المسير سطوراً لفروع أخرى ليست على هذه الورقة.");
    expect(p.signs).toEqual([]);
  });
  it("the run's screen names his branches too, not every branch", async () => {
    limited([B1]);
    expect((await open(RunPage)).html).toMatch(/data-testid="run-branches">الفرع الرئيسي</);
    at.shell = { ...sampleShell, can };
    expect((await open(RunPage)).html).not.toContain("run-branches");
  });
  it("a run of his own branch is whole: signed", async () => {
    limited([B1]);
    first("payroll_runs").branch_id = B1;
    db.tables.payroll_lines = db.tables.payroll_lines.filter((l) => l.branch_id === B1);
    const p = await paper(RunPage);
    expect(p.signs).toHaveLength(3);
    expect(p.notes).toEqual([]);
  });
  // a run approved for three branches: each branch balances by itself and no line names another
  const B3 = "aaaaaaaa-0000-4000-8000-0000000000b3";
  const three = (source_type: string) => {
    Object.assign(first("journal_entries"), { source_type, source_id: "src", description: null });
    db.tables.journal_lines = [[B1, 450000.75], [B2, 200000], [B3, 300000]].flatMap(([branch_id, v], i) => [
      { entry_id: D, account_id: "a1", branch_id, counterparty_branch_id: null, debit: v, credit: 0, currency: "SDG", memo: null, line_no: i * 2 + 1 },
      { entry_id: D, account_id: "a2", branch_id, counterparty_branch_id: null, debit: 0, credit: v, currency: "SDG", memo: null, line_no: i * 2 + 2 }]);
  };
  const reads3 = (ids: string[], all = false) => {
    at.shell = { ...sampleShell, can, allBranches: all, branches: [...sampleShell.branches, { ...sampleShell.branches[1], id: B3, nameAr: "فرع مدني" }].filter((b) => ids.includes(b.id)) };
    db.tables.journal_lines = db.tables.journal_lines.filter((l) => ids.includes(l.branch_id as string)); // what RLS leaves him
  };
  it.each(["payroll_run", "manual", "opening", "opening_stock", "year_close"])("%s with lines of three branches: one, two of three, all", async (kind) => {
    for (const [ids, all, total] of [[[B1], false, "450,000.75"], [[B1, B2], false, "650,000.75"], [[B1, B2, B3], true, "950,000.75"]] as const) {
      three(kind);
      reads3([...ids], all);
      const r = await open(JournalPage);
      const p = paperOf(r);
      const last = p.tables["قيد يومية"].at(-1);
      expect(last).toBe(` | ${all ? "المجموع" : "إجمالي هذه السطور"} |  | ${total} | ${total}`);
      expect(p.signs).toHaveLength(all ? 3 : 0);
      expect(p.notes).toEqual(all ? [] : ["تنبيه هذا إجمالي سطور فروعك وحدها: قد يضم القيد سطوراً لفروع أخرى ليست هنا."]);
      expect(r.html.includes("journal-part-screen"), "the screen says it too").toBe(!all);
      expect((r.html.match(/إجمالي هذه السطور/g) ?? []).length).toBe(all ? 0 : 2);
    }
  });
  it("an entry that can only be of his own branch has no notice: a sales invoice, a payroll run of his branch, and the reversal of either", async () => {
    limited([B1]);
    db.tables.payroll_runs = [{ id: "src", branch_id: B1 }];
    db.tables.journal_entries.push({ id: "orig", source_type: "payroll_run", source_id: "src" });
    for (const over of [{ source_type: "sales_invoice", source_id: "i", reversal_of: null }, { source_type: "payroll_run", source_id: "src", reversal_of: null }, { source_type: "reversal", source_id: "orig", reversal_of: "orig" }]) {
      Object.assign(first("journal_entries"), over);
      expect(await paper(JournalPage), over.source_type).toMatchObject({ signs: ["أعدّه", "راجعه", "اعتمده"], notes: [] });
    }
    Object.assign(db.tables.journal_entries[1], { source_type: "manual" });
    expect((await paper(JournalPage)).signs, "the reversal of a manual entry may be of several").toEqual([]);
  });
  it("an entry between branches, printed by a member of one: a part, not signed; by a member of both: whole", async () => {
    first("journal_entries").source_type = "voucher";
    db.tables.journal_lines[1] = { ...db.tables.journal_lines[1], counterparty_branch_id: B2 };
    expect(await paper(JournalPage)).toMatchObject({ signs: ["أعدّه", "راجعه", "اعتمده"], notes: [] });
    limited([B1]);
    const p = await paper(JournalPage);
    expect(p.signs).toEqual([]);
    expect(p.notes[0]).toBe("تنبيه هذه السطور جزء من القيد: سطور الفرع الآخر ليست هنا.");
    expect(p.tables["قيد يومية"].at(-1)).toContain("إجمالي هذه السطور");
  });
});

it("a payment of an invoice whose number the member cannot read says so, and never leaves the cell empty", async () => {
  db.tables.purchase_invoices = [];
  const r = await open(PaymentPage);
  expect(paperOf(r).tables["ما سدّده"][1]).toBe("1 | مستند لا يظهر رقمه لمن طبع هذه الورقة | 1,203 ج.س");
  expect(text(r.html)).toContain("فاتورة مشتريات (رقمها لا يظهر لك)");
});

describe("a read that fails stops the page (I1)", () => {
  it.each([
    ["purchase invoice", InvoicePage, ["companies", "purchase_invoices", "purchase_invoice_lines", "purchase_invoice_extra_costs", "document_payments", "items", "units", "suppliers", "warehouses", "purchase_orders", "purchase_return_lines", "cash_accounts", "branches"]],
    ["purchase return", ReturnPage, ["companies", "purchase_returns", "purchase_return_lines", "items", "units", "suppliers", "warehouses", "purchase_invoices", "batches", "branches"]],
    ["supplier payment", PaymentPage, ["companies", "vouchers", "voucher_allocations", "suppliers", "cash_accounts", "purchase_invoices", "branches"]],
    ["purchase order", OrderPage, ["companies", "purchase_orders", "purchase_order_lines", "items", "units", "suppliers", "warehouses", "branches"]],
    ["payroll run", RunPage, ["companies", "payroll_runs#1", "payroll_runs#2", "payroll_runs#3", "payroll_lines", "employees", "payroll_adjustments"]],
    ["journal entry", JournalPage, ["companies", "journal_entries", "journal_lines", "accounts"]],
    // the entry it reverses, then the payroll run that one approved: both say whether its lines can be of several branches
    ["reversal of a payroll entry", JournalPage, ["journal_entries#1", "journal_entries#2", "payroll_runs"]],
  ] as const)("%s: each of its reads", async (_n, Page, names) => {
    if (_n.startsWith("reversal")) {
      Object.assign(first("journal_entries"), { source_type: "reversal", source_id: "orig", reversal_of: "orig" });
      db.tables.journal_entries.push({ id: "orig", source_type: "payroll_run", source_id: D });
    }
    first("payroll_runs").corrects_run_id = D; // so the corrected run is read too
    vi.spyOn(console, "error").mockImplementation(() => {});
    for (const name of names) {
      db.fail = new Set([name]);
      reads.clear();
      const r = await open(Page);
      const drawn = r.html.includes('class="mz-pd ');
      expect({ name, drawn, stopped: r.errors.length > 0 }).toEqual({ name, drawn: false, stopped: true });
    }
  });
});
