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

// Printed inside the app, a document is the paper of its share link with the company's logo on it. `papers` = an answer
// of each type. That document_view and the link's function answer alike, and for whom, is tested in the database (supabase/tests/document_view)
// and end to end (e2e/in-app-print.spec.ts); here: both pages draw the answer they are given, whole and alike.
const C = "33333333-3333-4333-8333-333333333333", D = "aaaaaaaa-0000-4000-8000-00000000000d";
const [B1] = sampleShell.branches.map((b) => b.id);
const LOGO = `${C}/logo/11111111-1111-4111-8111-111111111111.png`;
const company = { name: "الاسم يوم الإصدار", legal_name: "شركة البائع", name_en: "Seller Co", tax_number: "TAX-THEN", commercial_registration: "CR-THEN", address: "شارع 1", city: "بحري", country: "السودان", phone: "0911 1", email: "seller@x.test" };
const NOW = { name: "الشركة اليوم", legal_name: null, name_en: null, tax_number: "TAX-NOW", commercial_registration: null, address: null, city: null, country: null, phone: null, email: null };
const branch = { name_ar: "فرع السوق", name_en: "Market", address: "السوق", phone: "0922 2" };
const contact = { phone: "0912 345 678", address: "الخرطوم بحري، المنطقة الصناعية، شارع المعونة، مبنى 12، الطابق الأرضي" };
const lines = [
  { line_no: 1, item_name_ar: "أسمنت", item_name_en: "Cement", unit_name_ar: "كيس", unit_name_en: "bag", qty: 3, unit_price: 111.5, discount: 21.25, tax_amount: 31.75, line_total: 345 },
  { line_no: 2, item_name_ar: "حديد", item_name_en: null, unit_name_ar: "طن", unit_name_en: null, qty: 1.5, unit_price: 2222, discount: 0, tax_amount: 41, line_total: 3374.01 },
];
const money = { currency: "SDG", subtotal: 5001, discount_total: 602, tax_total: 703, total: 5102 };
const pay = { salary_currency: "SDG", salary_basic: 9999, days_served: 29, absent_days: 1, late_minutes: 44, overtime_hours: 5, basic: 6000, absence: 201, late: 32, overtime: 153, allowances: 814, deductions: 125, adjustments: 46, advances: 507, net: 6148, paid_amount: 4000 };

const papers: Record<InAppPaper, Record<string, unknown>> = {
  sales_invoice: { type: "sales_invoice", company, branch, customer: { name: "المشتري يوم الإصدار", tax_number: "TAX-BUYER", commercial_registration: "CR-BUYER", ...contact }, lines,
      document: { ...money, number: "INV-1", date: "2026-12-01", due_date: "2026-12-31", status: "posted", paid_amount: 1104, balance_due: 3998, open_amount: 2905, change_amount: 6, notes: "ملاحظة الفاتورة" },
      payments: [{ method: "cash", currency: "SDG", amount: 1000, change_amount: 0 }, { method: "cash_usd", currency: "USD", amount: 0.5, change_amount: 0 }] },
  sales_quote: { type: "sales_quote", company: NOW, branch, customer: { name: "المشتري اليوم", ...contact }, lines, document: { ...money, number: "QT-1", date: "2026-12-02", valid_until: "2020-01-31", expired: true, status: "draft", notes: "ملاحظة العرض" } },
  sales_return: { type: "sales_return", company, branch, customer: { name: "المشتري يوم الإصدار" }, lines, payments: [{ method: "cash", currency: "SDG", amount: 808, change_amount: 0 }],
      document: { ...money, number: "SR-1", date: "2026-12-03", status: "posted", original_number: "INV-77", cash_refund: 808, balance_credit: 4294, notes: null } },
  customer_receipt: { type: "customer_receipt", company, branch, customer: { name: "المشتري يوم الإصدار" }, lines: [], allocations: [{ number: "INV-5", currency: "SDG", amount: 300 }, { number: "INV-6", currency: "SDG", amount: 311 }],
      debit_allocations: [{ kind: "opening_balance", date: "2026-10-04", reference: "OB-9", currency: "SDG", amount: 112 }, { kind: "earlier_debt", date: "2026-10-05", reference: null, currency: "SDG", amount: 100 }], on_account: 77,
      document: { number: "RV-1", date: "2026-12-04", status: "posted", currency: "SDG", amount: 900, method: "bank", reference: "TRX-3" } },
  purchase_order: { type: "purchase_order", company, branch, supplier: { name: "المورد يوم الإصدار" }, document: { number: "PO-1", date: "2026-12-05", expected_date: "2026-12-20", status: "sent", notes: "على دفعتين" },
      lines: [{ line_no: 1, item_name_ar: "أسمنت", item_name_en: "Cement", unit_name_ar: "كيس", unit_name_en: null, qty: 40 }] },
  payslip: { type: "payslip", company, branch, employee: { name: "سارة", code: "E-7" }, document: { number: "PR-1", month: "2026-12", kind: "regular", status: "approved", currency: "SDG", ...pay },
        lines: [{ kind: "allowance", code: "H", name_ar: "بدل سكن", amount: 81 }, { kind: "allowance", code: "T", name_ar: "بدل نقل", amount: 733 }, { kind: "deduction", code: "A", name_ar: "تأمين", amount: 125 }], adjustments: [{ kind: "bonus", amount: 46 }] },
};

const ALL = new Proxy({}, { get: () => true });
const only = (...names: string[]) => new Proxy({}, { get: (_t, k) => names.includes(String(k)) });
const LOGO_IMG = `<img class="mz-pd__logo" src="https://files.test/${LOGO}"`;
const put = (paper: InAppPaper, over: Record<string, unknown> = {}) => {
  db.tables = { companies: [{ id: C, logo_path: LOGO }] };
  db.rpc = { document_view: { ...papers[paper], ...over }, public_document_view: { ...papers[paper], ...over } };
};
const doc = (paper: InAppPaper) => papers[paper].document as Record<string, unknown>;
const inApp = (paper: string, query: Record<string, string> = {}, id = D) => route(PrintPage, { companyId: C, paper, id }, query);
const share = (query: Record<string, string> = {}) => route(SharePage, { token: "t" }, query);
const refused = async (paper: string, id?: string) => { const { html, errors } = await inApp(paper, {}, id); expect(html).not.toContain("mz-pd"); return errors.join("; "); };
/** Every word of the sheet, not only the fields the harness reads. */
const sheet = (h: string) => text(/<article class="mz-pd .*?<\/article>/.exec(h)![0]);

beforeEach(() => { reset(); at.shell = { ...sampleShell, can: ALL }; vi.spyOn(console, "error").mockImplementation(() => {}); });

describe.each(IN_APP_PAPERS)("%s", (paper) => {
  beforeEach(() => put(paper));

  it("the logo is on the paper printed inside the app and not on the share link's; the two are equal otherwise, in each language", async () => {
    for (const locale of ["ar", "en"] as const) {
      for (const query of [{}, { lang: "both" }] as Record<string, string>[]) {
        at.locale = locale;
        const [mine, theirs] = [await inApp(paper, query), await share(query)];
        expect(paperOf(mine)).toEqual(paperOf(theirs));
        expect(sheet(mine.html)).toBe(sheet(theirs.html));
        expect(mine.html).toContain(LOGO_IMG);
        expect(theirs.html).not.toContain("mz-pd__logo");
      }
    }
  });
  it("reads the member's view of the document and the logo, nothing else: no link is made or used, nothing is written", async () => {
    await inApp(paper);
    expect(db.asked).toEqual([{ name: "document_view", args: { p_company_id: C, p_doc_type: paper, p_doc_id: D } }]);
    expect([...reads]).toEqual([["companies", 1]]);
  });
  it("no logo uploaded, or its row not read: the same paper without one", async () => {
    const withLogo = paperOf(await inApp(paper));
    for (const none of [() => { db.tables.companies[0].logo_path = null; }, () => { db.fail = new Set(["companies"]); }]) {
      put(paper); none();
      const { html, errors } = await inApp(paper);
      expect(paperOf({ html, errors })).toEqual(withLogo);
      expect(html).not.toContain("mz-pd__logo");
    }
  });
  it("a member without the right of the document's page gets nothing, and nothing is read", async () => {
    for (const shell of [{ ...sampleShell, can: only() }, { ...sampleShell, can: only("posUse", "inventoryItems", "settingsManage") }, null]) {
      reads.clear(); db.asked = [];
      at.shell = shell;
      expect(await refused(paper)).toBe("");
      expect([...reads.keys()]).toEqual([]);
      expect(db.asked).toEqual([]);
    }
  });
  it("absent, not his, or a draft without a paper: not found, whatever the reason; a malformed id is not even asked for", async () => {
    for (const code of ["NOT_FOUND", "NOT_A_MEMBER", "VALIDATION_FAILED"]) {
      db.rpc.document_view = new Error(code);
      expect(await refused(paper), code).toBe("not found");
    }
    db.asked = [];
    expect(await refused(paper, "1 or 1=1")).toBe("not found");
    expect(db.asked).toEqual([]);
  });
  it("a view that fails stops the page: never an empty paper, and never «not found»", async () => {
    for (const code of ["MFA_REQUIRED", "boom"]) {
      db.rpc.document_view = new Error(code);
      expect(await refused(paper), code).toBe("read failed: printed document");
    }
  });
});

it("an unknown paper is not found", async () => { expect(await refused("customer_statement")).toBe("not found"); });

describe("each paper asks for the right of its own document", () => {
  it.each([["sales_invoice", "salesCreate"], ["sales_invoice", "customersView"], ["sales_quote", "salesPost"], ["sales_return", "returnPost"], ["payslip", "hrPayrollView"]] as const)("%s with %s", async (paper, right) => {
    put(paper);
    at.shell = { ...sampleShell, can: only(right) };
    expect(paperOf(await inApp(paper)).title).toBeTruthy();
  });
  it.each([["payslip", ["hrView", "hrEmployees", "hrPayrollPrepare", "salesCreate"]], ["sales_quote", ["customersView", "returnPost"]], ["purchase_order", ["purchaseOrder"]], ["customer_receipt", ["salesCreate", "receiptPost"]]] as const)("%s is not for %s", async (paper, rights) => {
    put(paper);
    at.shell = { ...sampleShell, can: only(...rights) };
    await refused(paper);
    expect(db.asked).toEqual([]);
  });
});

it("a document not in force is marked, as on its link", async () => {
  put("sales_invoice", { document: { ...doc("sales_invoice"), status: "cancelled", open_amount: 0 } });
  expect(paperOf(await inApp("sales_invoice"))).toMatchObject({ status: "ملغى", mark: "ملغى", totals: { "المتبقي على العميل": "0 ج.س" } });
  put("purchase_order", { document: { ...doc("purchase_order"), status: "closed" } });
  expect(paperOf(await inApp("purchase_order")).mark).toBeTruthy();
  put("sales_quote", { document: { ...doc("sales_quote"), status: "rejected" } });
  expect(paperOf(await inApp("sales_quote")).mark).toBe("مرفوض");
});

describe("the findings of the first review", () => {
  it("1: what is still owed is the view's own figure for a member of one branch, never «—» and never worked out here", async () => {
    at.shell = { ...sampleShell, allBranches: false, branches: sampleShell.branches.slice(0, 1), can: ALL };
    put("sales_invoice");
    const r = await inApp("sales_invoice");
    expect(paperOf(r).totals).toMatchObject({ "المتبقي على العميل": "2,905 ج.س", "حُصّل بعد البيع": "1,093 ج.س" });
    expect(sheet(r.html)).not.toContain(": —");
    expect(r.html).not.toContain("mz-banner");
  });
  it("2: the payslip of an employee who moved: his name is the view's, no row of his is read", async () => {
    put("payslip");
    expect(sheet((await inApp("payslip")).html)).toContain("سارة");
    expect(reads.has("employees")).toBe(false);
  });
  it("5: a draft quote: the seller and the buyer as they are now, with no mark", async () => {
    put("sales_quote", { document: { ...doc("sales_quote"), expired: false, valid_until: "2099-01-31" } });
    const p = paperOf(await inApp("sales_quote"));
    expect(p.mark).toBeFalsy();
    expect(p.boxes[1]).toContain("العميل: المشتري اليوم");
    expect(sheet((await inApp("sales_quote")).html)).toContain("الشركة اليوم");
  });
});

it("the customer's phone and address stand in his box, in the app as on the link, and only when they are written", async () => {
  for (const paper of ["sales_invoice", "sales_quote"] as const) {
    put(paper);
    for (const p of [paperOf(await inApp(paper)), paperOf(await share())]) {
      expect(p.boxes[1]).toContain(`الهاتف: ${contact.phone}`);
      expect(p.boxes[1]).toContain(`العنوان: ${contact.address}`);
    }
    put(paper, { customer: { name: "المشتري" } });
    for (const p of [paperOf(await inApp(paper)), paperOf(await share())]) expect(p.boxes[1]).toEqual(["بيانات العميل", "العميل: المشتري"]);
  }
});

const RUN = "bbbbbbbb-0000-4000-8000-00000000000b";
it.each([["sales_invoice", `sales/invoices/${D}`], ["sales_quote", `sales/quotes/${D}`], ["sales_return", `sales/returns/${D}`], ["customer_receipt", `sales/receipts/${D}`], ["purchase_order", `purchases/orders/${D}`], ["payslip", `hr/payroll/${RUN}`]] as const)("%s: the way back is the document's own page, on the branch he works on, and it is not on the paper", async (paper, page) => {
  put(paper);
  const { html } = await inApp(paper, { branch: B1, run: RUN });
  const links = [...html.matchAll(/<a [^>]*href="([^"]*)"/g)].map((m) => m[1]);
  expect(links).toEqual([`/${C}/${page}?branch=${B1}`]);
  expect(html).toMatch(new RegExp(`<div class="mz-no-print">(?:(?!</div>).)*href="${links[0].replace("?", "\\?")}"`));
});
it("a payslip opened without its run, or with something else in its place: back to the list of runs", async () => {
  put("payslip");
  for (const run of [undefined, "", "../../settings", "//evil.test"]) {
    const { html } = await inApp("payslip", run === undefined ? {} : { run });
    expect([...html.matchAll(/<a [^>]*href="([^"]*)"/g)].map((m) => m[1].split("?")[0])).toEqual([`/${C}/hr/payroll`]);
  }
});
