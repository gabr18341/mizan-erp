import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/anon", async () => (await import("./paper")).mocks.supabase);
vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("next/server", async (real) => ({ ...(await real<object>()), connection: async () => {} }));
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("./paper")).mocks.shell);

import PrintPage from "@/app/(app)/[companyId]/print/[paper]/[id]/page";
import SharePage from "@/app/share/[token]/page";
import { sampleShell } from "@/app/design/sample";
import { IN_APP_PAPERS } from "@/lib/print/in-app";
import type { InAppPaper } from "@/lib/print/in-app";
import { at, db, paperOf, reads, reset, route, text } from "./paper";

// Printed inside the app, a document is the paper of its share link with the company's logo on it. For each type: `rows` are the document's
// rows in the database, `twin` is what public_document_view (migration 20270122000005) answers for those same rows, written from its SQL.
const C = "33333333-3333-4333-8333-333333333333", D = "aaaaaaaa-0000-4000-8000-00000000000d";
const [B1] = sampleShell.branches.map((b) => b.id);
const LOGO = `${C}/logo/11111111-1111-4111-8111-111111111111.png`;
const SELLER = { v: 1, name: "الاسم يوم الإصدار", legal_name: "شركة البائع", name_en: "Seller Co", tax_number: "TAX-THEN", commercial_registration: "CR-THEN", address: "شارع 1", city: "بحري", country: "السودان", phone: "0911 1", email: "seller@x.test" };
const company = Object.fromEntries(Object.entries(SELLER).filter(([k]) => k !== "v"));
const NOW = { name: "الشركة اليوم", legal_name: null, name_en: null, tax_number: "TAX-NOW", commercial_registration: null, address: null, city: null, country: null, phone: null, email: null };
const BUYER = { v: 1, kind: "customer", code: "C-1", name: "المشتري يوم الإصدار", tax_number: "TAX-BUYER", commercial_registration: "CR-BUYER", phone: "0999 secret" };
const branch = { name_ar: "فرع السوق", name_en: "Market", address: "السوق", phone: "0922 2" };

const rowLines = [
  { line_no: 1, qty: 3, unit_price: 111.5, discount: 20.05, header_discount: 1.2, tax_amount: 31.75, line_total: 345, items: { name_ar: "أسمنت", name_en: "Cement" }, item_units: { units: { name_ar: "كيس", name_en: "bag" } } },
  { line_no: 2, qty: 1.5, unit_price: 2222, discount: 0, header_discount: 0, tax_amount: 41, line_total: 3374.01, items: { name_ar: "حديد", name_en: null }, item_units: { units: { name_ar: "طن", name_en: null } } },
];
const lines = [
  { line_no: 1, item_name_ar: "أسمنت", item_name_en: "Cement", unit_name_ar: "كيس", unit_name_en: "bag", qty: 3, unit_price: 111.5, discount: 21.25, tax_amount: 31.75, line_total: 345 },
  { line_no: 2, item_name_ar: "حديد", item_name_en: null, unit_name_ar: "طن", unit_name_en: null, qty: 1.5, unit_price: 2222, discount: 0, tax_amount: 41, line_total: 3374.01 },
];
const live = { name: "المشتري اليوم", tax_number: "TAX-LATER", commercial_registration: null };
const money = { currency: "SDG", subtotal: 5001, discount_total: 602, tax_total: 703, total: 5102 };
const kept = { party_snapshot: BUYER, seller_snapshot: SELLER, branch_id: B1, id: D, company_id: C };

type Case = { rows: Record<string, Record<string, unknown>[]>; twin: Record<string, unknown> };
const cases: Record<InAppPaper, () => Case> = {
  sales_invoice: () => ({
    rows: {
      sales_invoices: [{ ...kept, ...money, number: "INV-1", invoice_date: "2026-12-01", due_date: "2026-12-31", status: "posted", customer_id: "c1", customers: live, paid_amount: 1104, balance_due: 3998, change_amount: 6, notes: "ملاحظة الفاتورة" }],
      sales_invoice_lines: rowLines, sales_invoice_open: [{ invoice_id: D, open_amount: 2905, allocated: 1093 }],
      document_payments: [{ document_type: "sales_invoice", method: "cash", currency: "SDG", amount: 1000, change_amount: 0 }, { document_type: "sales_invoice", method: "cash_usd", currency: "USD", amount: 0.5, change_amount: 0 }, { document_type: "sales_return", method: "bank", currency: "SDG", amount: 9, change_amount: 0 }],
    },
    twin: { type: "sales_invoice", company, branch, customer: { name: BUYER.name, tax_number: "TAX-BUYER", commercial_registration: "CR-BUYER" }, lines,
      document: { ...money, number: "INV-1", date: "2026-12-01", due_date: "2026-12-31", status: "posted", paid_amount: 1104, balance_due: 3998, open_amount: 2905, change_amount: 6, notes: "ملاحظة الفاتورة" },
      payments: [{ method: "cash", currency: "SDG", amount: 1000, change_amount: 0 }, { method: "cash_usd", currency: "USD", amount: 0.5, change_amount: 0 }] },
  }),
  sales_quote: () => ({
    rows: { sales_quotes: [{ ...kept, ...money, number: "QT-1", quote_date: "2026-12-02", valid_until: "2020-01-31", status: "draft", customers: live, seller_snapshot: null, party_snapshot: null, notes: "ملاحظة العرض" }], sales_quote_lines: rowLines },
    // a draft kept no seller and no buyer: both as they are now; past its date
    twin: { type: "sales_quote", company: NOW, branch, customer: { name: live.name }, lines, document: { ...money, number: "QT-1", date: "2026-12-02", valid_until: "2020-01-31", expired: true, status: "draft", notes: "ملاحظة العرض" } },
  }),
  sales_return: () => ({
    rows: {
      sales_returns: [{ ...kept, ...money, number: "SR-1", return_date: "2026-12-03", status: "posted", original_invoice_id: "i77", customers: live, cash_refund: 808, balance_credit: 4294, notes: null }],
      sales_return_lines: rowLines, sales_invoices: [{ id: "i77", number: "INV-77" }], document_payments: [{ document_type: "sales_return", method: "cash", currency: "SDG", amount: 808, change_amount: 0 }],
    },
    twin: { type: "sales_return", company, branch, customer: { name: BUYER.name }, lines, payments: [{ method: "cash", currency: "SDG", amount: 808, change_amount: 0 }],
      document: { ...money, number: "SR-1", date: "2026-12-03", status: "posted", original_number: "INV-77", cash_refund: 808, balance_credit: 4294, notes: null } },
  }),
  customer_receipt: () => ({
    rows: {
      vouchers: [{ ...kept, type: "receipt", party_type: "customer", party_id: "c1", number: "RV-1", voucher_date: "2026-12-04", status: "posted", currency: "SDG", amount: 900, cash_account_id: "x1", reference: "TRX-3" }],
      cash_accounts: [{ id: "x1", kind: "bank" }], customers: [{ id: "c1", ...live }],
      voucher_allocations: [["sales_invoice", "i6", 311], ["customer_debit", "j2", 100], ["sales_invoice", "i5", 300], ["customer_debit", "j1", 112]].map(([document_type, document_id, amount]) => ({ voucher_id: D, document_type, document_id, amount, currency: "SDG", rate_pay: 1 })),
      sales_invoices: [{ id: "i6", number: "INV-6", due_date: "2026-11-30", invoice_date: "2026-11-01", posted_at: "x" }, { id: "i5", number: "INV-5", due_date: "2026-10-30", invoice_date: "2026-11-02", posted_at: "x" }],
      journal_lines: [{ id: "j1", line_no: 2, entry_date: "2026-10-04", journal_entries: { source_type: "customer_opening", source_id: "o1" } }, { id: "j2", line_no: 1, entry_date: "2026-10-05", journal_entries: { source_type: "manual", source_id: null } }],
      customer_opening_lines: [{ opening_id: "o1", line_no: 1, reference: "OB-WRONG" }, { opening_id: "o1", line_no: 2, reference: "OB-9" }],
    },
    twin: { type: "customer_receipt", company, branch, customer: { name: BUYER.name }, lines: [], allocations: [{ number: "INV-5", currency: "SDG", amount: 300 }, { number: "INV-6", currency: "SDG", amount: 311 }],
      debit_allocations: [{ kind: "opening_balance", date: "2026-10-04", reference: "OB-9", currency: "SDG", amount: 112 }, { kind: "earlier_debt", date: "2026-10-05", reference: null, currency: "SDG", amount: 100 }], on_account: 77,
      document: { number: "RV-1", date: "2026-12-04", status: "posted", currency: "SDG", amount: 900, method: "bank", reference: "TRX-3" } },
  }),
  purchase_order: () => ({
    rows: {
      purchase_orders: [{ ...kept, party_snapshot: { ...BUYER, kind: "supplier", name: "المورد يوم الإصدار" }, supplier_id: "s1", number: "PO-1", order_date: "2026-12-05", expected_date: "2026-12-20", status: "sent", notes: "على دفعتين" }],
      purchase_order_lines: [{ line_no: 1, item_id: "i1", unit_id: "u1", qty: 40, unit_cost: 8123, received_qty: 7 }],
      items: [{ id: "i1", name_ar: "أسمنت", name_en: "Cement" }], units: [{ id: "u1", name_ar: "كيس", name_en: null }], suppliers: [{ id: "s1", name: "المورد اليوم" }],
    },
    twin: { type: "purchase_order", company, branch, supplier: { name: "المورد يوم الإصدار" }, document: { number: "PO-1", date: "2026-12-05", expected_date: "2026-12-20", status: "sent", notes: "على دفعتين" },
      lines: [{ line_no: 1, item_name_ar: "أسمنت", item_name_en: "Cement", unit_name_ar: "كيس", unit_name_en: null, qty: 40 }] },
  }),
  payslip: () => {
    const pay = { salary_currency: "SDG", salary_basic: 9999, days_served: 29, absent_days: 1, late_minutes: 44, overtime_hours: 5, basic: 6000, absence: 201, late: 32, overtime: 153, allowances: 814, deductions: 125, adjustments: 46, advances: 507, net: 6148, paid_amount: 4000 };
    return {
      rows: {
        payroll_lines: [{ id: D, run_id: "r1", employee_id: "e1", branch_id: B1, ...pay, employer_contributions: 7777, components: [
          { kind: "deduction", code: "A", name_ar: "تأمين", amount: 125, account_id: "secret" }, { kind: "allowance", code: "T", name_ar: "بدل نقل", amount: 733 }, { kind: "employer", code: "E", name_ar: "حصة الشركة", amount: 7777 }, { kind: "allowance", code: "H", name_ar: "بدل سكن", amount: 81 }] }],
        payroll_runs: [{ id: "r1", number: "PR-1", month: "2026-12-01", kind: "regular", status: "approved", seller_snapshot: SELLER }],
        employees: [{ id: "e1", full_name: "سارة", code: "E-7", bank_account_display: "BANK-1" }], payroll_adjustments: [{ line_id: D, kind: "bonus", amount: 46, reason: "سبب داخلي" }],
      },
      twin: { type: "payslip", company, branch, employee: { name: "سارة", code: "E-7" }, document: { number: "PR-1", month: "2026-12", kind: "regular", status: "approved", currency: "SDG", ...pay },
        lines: [{ kind: "allowance", code: "H", name_ar: "بدل سكن", amount: 81 }, { kind: "allowance", code: "T", name_ar: "بدل نقل", amount: 733 }, { kind: "deduction", code: "A", name_ar: "تأمين", amount: 125 }], adjustments: [{ kind: "bonus", amount: 46 }] },
    };
  },
};

const ALL = new Proxy({}, { get: () => true });
const only = (...names: string[]) => new Proxy({}, { get: (_t, k) => names.includes(String(k)) });
const LOGO_IMG = `<img class="mz-pd__logo" src="https://files.test/${LOGO}"`;
const put = (paper: InAppPaper) => {
  const { rows, twin } = cases[paper]();
  db.tables = { ...rows, companies: [{ id: C, ...NOW, logo_path: LOGO, timezone: "Africa/Khartoum" }], branches: [{ id: B1, ...branch }] };
  db.rpc.public_document_view = twin;
};
const inApp = (paper: string, query: Record<string, string> = {}, id = D) => route(PrintPage, { companyId: C, paper, id }, query);
const share = (query: Record<string, string> = {}) => route(SharePage, { token: "t" }, query);
const refused = async (paper: string, id?: string) => { const { html, errors } = await inApp(paper, {}, id); expect(html).not.toContain("mz-pd"); return errors.join("; "); };

beforeEach(() => { reset(); at.shell = { ...sampleShell, allBranches: true, can: ALL }; vi.spyOn(console, "error").mockImplementation(() => {}); });

describe.each(IN_APP_PAPERS)("%s", (paper) => {
  beforeEach(() => put(paper));

  it("the logo is on the paper printed inside the app and not on the share link's; the two are equal otherwise, in each language", async () => {
    for (const locale of ["ar", "en"] as const) {
      for (const query of [{}, { lang: "both" }] as Record<string, string>[]) {
        at.locale = locale;
        const [mine, theirs] = [await inApp(paper, query), await share(query)];
        expect(paperOf(mine)).toEqual(paperOf(theirs));
        // not only the fields the harness reads: every word of the sheet
        const sheet = (h: string) => text(/<article class="mz-pd .*?<\/article>/.exec(h)![0]);
        expect(sheet(mine.html)).toBe(sheet(theirs.html));
        expect(mine.html).toContain(LOGO_IMG);
        expect(theirs.html).not.toContain("mz-pd__logo");
        expect(mine.html, "nothing is missing on it").not.toContain("mz-banner");
      }
    }
  });
  it("makes no link, reads none and changes nothing: no RPC is called", async () => {
    await inApp(paper);
    expect(db.asked).toEqual([]);
  });
  it("no logo uploaded: the same paper without one", async () => {
    const withLogo = paperOf(await inApp(paper));
    db.tables.companies[0].logo_path = null;
    const { html, errors } = await inApp(paper);
    expect(paperOf({ html, errors })).toEqual(withLogo);
    expect(html).not.toContain("mz-pd__logo");
  });
  it("a member without the right of the document's page gets nothing, and nothing is read", async () => {
    for (const can of [only(), only("posUse", "inventoryItems", "settingsManage")]) {
      reads.clear();
      at.shell = { ...sampleShell, can };
      expect(await refused(paper)).toBe("");
      expect([...reads.keys()]).toEqual([]);
    }
    at.shell = null; // not a member of this company
    expect(await refused(paper)).toBe("");
  });
  it("a document he cannot read (another branch, another company), or a malformed id: not found", async () => {
    const head = Object.keys(cases[paper]().rows)[0];
    db.tables[head] = [];
    expect(await refused(paper)).toBe("not found");
    expect(await refused(paper, "1 or 1=1")).toBe("not found");
  });
  it("a read that fails stops the page: a paper with a part missing never comes out", async () => {
    await inApp(paper);
    const counts = new Map(reads), tables = [...counts.keys()];
    expect(tables.length).toBeGreaterThan(3);
    for (const name of tables) {
      for (let n = 1; n <= counts.get(name)!; n++) {
        reads.clear();
        // the company's time zone (a quote's day) falls back to Khartoum, as everywhere
        if (paper === "sales_quote" && name === "companies" && n === 1) continue;
        db.fail = new Set([`${name}#${n}`]);
        const { html, errors } = await inApp(paper);
        expect(errors, `${name}#${n}`).not.toEqual([]);
        expect(html, `${name}#${n}`).not.toContain("mz-pd__title");
      }
    }
  });
});

it("an unknown paper is not found", async () => { expect(await refused("customer_statement")).toBe("not found"); });

describe("each paper asks for the right of its own document", () => {
  it.each([["sales_invoice", "salesCreate"], ["sales_invoice", "customersView"], ["sales_quote", "salesPost"], ["sales_return", "returnPost"], ["payslip", "hrPayrollView"]] as const)("%s with %s", async (paper, right) => {
    put(paper);
    at.shell = { ...sampleShell, allBranches: true, can: only(right) };
    expect(paperOf(await inApp(paper)).title).toBeTruthy();
  });
  it.each([["payslip", ["hrView", "hrEmployees", "hrPayrollPrepare", "salesCreate"]], ["sales_quote", ["customersView", "returnPost"]], ["purchase_order", ["purchaseOrder"]], ["customer_receipt", ["salesCreate", "receiptPost"]]] as const)("%s is not for %s", async (paper, rights) => {
    put(paper);
    at.shell = { ...sampleShell, allBranches: true, can: only(...rights) };
    await refused(paper);
  });
});

describe("what has no paper", () => {
  it("a draft invoice, a draft receipt, another voucher, the payslip of a draft or cancelled run", async () => {
    put("sales_invoice"); db.tables.sales_invoices[0].status = "draft";
    expect(await refused("sales_invoice")).toBe("not found");
    for (const over of [{ status: "draft" }, { type: "payment" }, { party_type: "supplier" }]) { put("customer_receipt"); Object.assign(db.tables.vouchers[0], over); expect(await refused("customer_receipt")).toBe("not found"); }
    for (const status of ["draft", "cancelled"]) { put("payslip"); db.tables.payroll_runs[0].status = status; expect(await refused("payslip")).toBe("not found"); }
  });
});

it("a document not in force is marked, as on its link", async () => {
  put("sales_invoice"); db.tables.sales_invoices[0].status = "cancelled";
  const p = paperOf(await inApp("sales_invoice"));
  expect(p).toMatchObject({ status: "ملغى", mark: "ملغى" });
  expect(p.totals).toMatchObject({ "المتبقي على العميل": "0 ج.س" });
  put("purchase_order"); db.tables.purchase_orders[0].status = "closed";
  expect(paperOf(await inApp("purchase_order")).mark).toBeTruthy();
  put("sales_quote"); Object.assign(db.tables.sales_quotes[0], { status: "rejected" });
  expect(paperOf(await inApp("sales_quote")).mark).toBe("مرفوض");
});

describe("what is still owed on an invoice is the whole figure or none", () => {
  const OWED = "المتبقي على العميل", SINCE = "حُصّل بعد البيع";
  const aging = (items: unknown[]) => ({ branch_scoped: true, rows: [{ customer_id: "c1", items }] });
  beforeEach(() => { put("sales_invoice"); at.shell = { ...sampleShell, allBranches: false, can: ALL }; });
  const printed = async () => { const r = await inApp("sales_invoice"); return { totals: paperOf(r).totals, warned: r.html.includes("mz-banner") }; };

  it("a member of some branches: a receipt of another branch is counted, from the customer's aging", async () => {
    db.rpc.report_ar_aging = aging([{ kind: "invoice", invoice_id: "another", open: 11, owed: 11 }, { kind: "invoice", invoice_id: D, open: 1905, owed: 1900 }]);
    const p = await printed();
    expect(p.totals).toMatchObject({ [OWED]: "1,905 ج.س", [SINCE]: "2,093 ج.س" });
    expect(p.warned).toBe(false);
    expect(db.asked).toEqual([{ name: "report_ar_aging", args: { p_company_id: C, p_filters: { customer_id: "c1" } } }]);
  });
  it("not listed there, refused or failed: «—» and no guess, and the page says so (not the paper)", async () => {
    for (const answer of [aging([]), { rows: [] }, new Error("INSUFFICIENT_PERMISSION"), new Error("boom")]) {
      db.rpc.report_ar_aging = answer;
      const p = await printed();
      expect(p.totals[OWED]).toBe("—");
      expect(p.totals).not.toHaveProperty(SINCE);
      expect(p.totals["المدفوع"]).toBe("1,104 ج.س");
      expect(p.warned).toBe(true);
    }
  });
  it("nothing left by the receipts he sees, or nothing sold on credit: 0, and no question", async () => {
    db.tables.sales_invoice_open[0].open_amount = 0;
    expect((await printed()).totals[OWED]).toBe("0 ج.س");
    db.tables.sales_invoice_open[0].open_amount = null; db.tables.sales_invoices[0].balance_due = 0;
    expect((await printed()).totals[OWED]).toBe("0 ج.س");
    expect(db.asked).toEqual([]);
  });
  it("a member of every branch who may not read receipts (null) does not get the credit part of the sale instead", async () => {
    at.shell = { ...sampleShell, allBranches: true, can: ALL };
    db.tables.sales_invoice_open[0].open_amount = null;
    expect((await printed()).totals[OWED]).toBe("—");
  });
});

/** The classes of the elements around the first `needle` of the page, outermost first. */
function around(html: string, needle: string): string[] {
  const open: string[] = [];
  for (const m of html.slice(0, html.indexOf(needle)).matchAll(/<(\/?)([a-z][a-z0-9]*)([^>]*?)(\/?)>/g)) {
    if (m[1]) open.pop();
    else if (!m[4] && !/^(img|link|meta|br|input|hr)$/.test(m[2])) open.push(/class="([^"]*)"/.exec(m[3])?.[1] ?? "");
  }
  return open;
}
it("the warning about «—» is for the person at the screen: it is on the page, never on the paper", async () => {
  put("sales_return"); db.tables.sales_invoices = [];
  const { html } = await inApp("sales_return");
  const where = around(html, '<div class="mz-banner');
  expect(where).toContain("mz-no-print");
  expect(where.join(" ")).not.toContain("mz-pd");
});
it.each([["sales_invoice", "sales/invoices/"], ["sales_quote", "sales/quotes/"], ["sales_return", "sales/returns/"], ["customer_receipt", "sales/receipts/"], ["purchase_order", "purchases/orders/"], ["payslip", "hr/payroll/"]] as const)("%s: the way back is the document's own page, on the branch he works on", async (paper, page) => {
  put(paper);
  const { html } = await inApp(paper, { branch: B1 });
  const href = `/${C}/${page}${paper === "payslip" ? "r1" : D}?branch=${B1}`;
  expect([...html.matchAll(/<a [^>]*href="([^"]*)"/g)].map((m) => m[1])).toEqual([href]);
  expect(around(html, `href="${href}"`)).toContain("mz-no-print");
});

describe("what a member may not read is «—», never an empty place", () => {
  it("a receipt: another branch's invoice, a debt of a journal he does not read", async () => {
    put("customer_receipt"); db.tables.sales_invoices = db.tables.sales_invoices.slice(1); db.tables.journal_lines = [];
    const r = await inApp("customer_receipt");
    const [settled, debts] = Object.values(paperOf(r).tables);
    expect(settled.slice(1)).toEqual(["INV-5 | 300 ج.س", "— | 311 ج.س"]);
    expect(debts.slice(1).sort()).toEqual(["دين سابق | — | 100 ج.س", "دين سابق | — | 112 ج.س"]);
    expect(r.html).toContain("77 ج.س");
    expect(r.html).toContain("mz-banner");
  });
  it.each(["sales_invoices", "journal_lines", "customer_opening_lines"])("a receipt with only %s out of his reach: the page says so", async (table) => {
    put("customer_receipt"); db.tables[table] = [];
    expect((await inApp("customer_receipt")).html).toContain("mz-banner");
  });
  it("a return whose invoice he may not open", async () => {
    put("sales_return"); db.tables.sales_invoices = [];
    const r = await inApp("sales_return");
    expect(paperOf(r).boxes[0]).toContain("عن الفاتورة: —");
    expect(r.html).toContain("mz-banner");
  });
});

it("a pound receipt of a dollar customer: the rest is worked out at the rate it paid", async () => {
  put("customer_receipt");
  Object.assign(db.tables.vouchers[0], { amount: 100000 });
  db.tables.voucher_allocations = [{ voucher_id: D, document_type: "sales_invoice", document_id: "i5", amount: 33.33, currency: "USD", rate_pay: 2600.5 }];
  expect((await inApp("customer_receipt")).html).toContain("13,325.33 ج.س"); // 100,000 - 86,674.67 (33.33 x 2,600.5 = 86,674.665, half up)
});
