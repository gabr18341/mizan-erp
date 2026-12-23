import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/anon", async () => (await import("./paper")).mocks.supabase);
vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("next/server", async (real) => ({ ...(await real<object>()), connection: async () => {} }));
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("./paper")).mocks.shell);

import VoucherPage from "@/app/(app)/[companyId]/accounting/vouchers/[id]/page";
import TransferPage from "@/app/(app)/[companyId]/inventory/transfers/[id]/page";
import PrintPage from "@/app/(app)/[companyId]/print/[paper]/[id]/page";
import OrderPage from "@/app/(app)/[companyId]/purchases/orders/[id]/page";
import SharePage from "@/app/share/[token]/page";
import { sampleShell } from "@/app/design/sample";
import { at, db, paperOf, reset, route } from "./paper";

// T009: the party and company fields on paper. Each label is read beside its own value (paper.ts takes both from one row), every value is another, and
// a field that is not set has no row, no label and no empty box.
const C = "33333333-3333-4333-8333-333333333333", D = "aaaaaaaa-0000-4000-8000-00000000000d";
const [B1, B2] = sampleShell.branches.map((b) => b.id);
const company = { name: "الاسم التجاري", legal_name: "شركة البائع", name_en: null, tax_number: "TAX-1", commercial_registration: null, address: null, city: null, country: null, phone: null, email: null };
const money = { currency: "SDG", subtotal: 900, discount_total: 0, tax_total: 0, total: 900, notes: null };
const lines = [{ line_no: 1, item_name_ar: "أسمنت", item_name_en: null, unit_name_ar: "كيس", unit_name_en: null, qty: 9, unit_price: 100, discount: 0, tax_amount: 0, line_total: 900 }];
const BANKS = [{ bank_name: "بنك النيل", account_name: "شركة البائع المحدودة", account_no: "0012345", iban: "SD2129010501234001" }, { bank_name: "بنك البحر", account_name: "فرع السوق", account_no: "778899" }];
const FOOTER = "البضاعة المباعة ترد خلال 3 أيام\nمع أصل الفاتورة";
type Over = { doc?: object; customer?: object; branch?: object };
const invoice = ({ doc, customer, branch }: Over = {}) => ({ type: "sales_invoice", company, branch: { name_ar: "فرع السوق", name_en: null, address: null, phone: null, ...branch }, customer: { name: "المشتري", ...customer }, lines, payments: [],
  document: { ...money, number: "INV-1", date: "2026-12-01", due_date: null, status: "posted", paid_amount: 0, balance_due: 900, open_amount: 900, change_amount: 0 }, ...doc });
const quote = ({ doc, customer }: Over = {}) => ({ type: "sales_quote", company, branch: null, customer: { name: "المشتري", ...customer }, lines,
  document: { ...money, number: "QT-1", date: "2026-12-02", valid_until: "2026-12-16", expired: false, status: "sent" }, ...doc });
const ALL = new Proxy({}, { get: () => true });
const share = async (doc: unknown, query: Record<string, string> = {}) => { db.rpc.public_document_view = doc; return paperOf(await route(SharePage, { token: "t" }, query)); };
const inApp = async (paper: string, doc: unknown) => { db.rpc.document_view = doc; return paperOf(await route(PrintPage, { companyId: C, paper, id: D })); };

beforeEach(() => {
  reset();
  at.shell = { ...sampleShell, can: ALL };
  db.tables = { companies: [{ id: C, ...company, logo_path: null, timezone: "Africa/Khartoum" }] };
});

describe("the footer and the bank accounts of the company, under an invoice and a quote", () => {
  const printed = ["للتحويل إلى حسابنا البنكبنك النيلاسم الحسابشركة البائع المحدودةرقم الحساب0012345الآيبانSD21 2901 0501 2340 01", "البنكبنك البحراسم الحسابفرع السوقرقم الحساب778899", "الشروط البضاعة المباعة ترد خلال 3 أيام مع أصل الفاتورة"];
  const squeeze = (xs: string[]) => xs.map((x) => x.replace(/\s+/g, ""));
  it.each([["a link", (d: unknown) => share(d)], ["the app", null]] as const)("on %s: each value after its own label, the accounts one by one, the footer's lines in their order", async (_n, how) => {
    for (const [paper, doc] of [["sales_invoice", invoice({ doc: { bank_accounts: BANKS, invoice_footer: FOOTER } })], ["sales_quote", quote({ doc: { bank_accounts: BANKS, invoice_footer: FOOTER } })]] as const) {
      const p = await (how ? how(doc) : inApp(paper, doc));
      expect(squeeze(p.notes), paper).toEqual(squeeze(printed));
      expect(p.facts).toMatchObject({ "البنك": "بنك البحر", "رقم الحساب": "778899" }); // the last of two rows of the same label
    }
  });
  it("one account without an IBAN, no footer: its three rows alone", async () => {
    const p = await share(invoice({ doc: { bank_accounts: [BANKS[1]] } }));
    expect(p.facts).toEqual({ "البنك": "بنك البحر", "اسم الحساب": "فرع السوق", "رقم الحساب": "778899" });
    expect(p.notes).toHaveLength(1);
    expect(p.notes[0]).not.toMatch(/الشروط|الآيبان/);
  });
  it("neither set: nothing is added under the document", async () => {
    expect((await share(invoice())).notes).toEqual([]);
    expect((await share(quote())).notes).toEqual([]);
  });
  it("in English the labels are English", async () => {
    at.locale = "en";
    expect((await share(invoice({ doc: { bank_accounts: [BANKS[0]] } }))).facts).toEqual({ Bank: "بنك النيل", "Account name": "شركة البائع المحدودة", "Account number": "0012345", IBAN: "SD21 2901 0501 2340 01" });
  });
  it("a return prints neither", async () => {
    const p = await share({ ...invoice({ doc: { bank_accounts: BANKS, invoice_footer: FOOTER } }), type: "sales_return", document: { ...money, number: "SR-1", date: "2026-12-03", status: "posted", original_number: "INV-1", cash_refund: 0, balance_credit: 900 } });
    expect(p.notes).toEqual([]);
  });
});

describe("the customer's English name", () => {
  const customer = { name_en: "Buyer Trading" };
  it("on the English and the bilingual paper, not on the Arabic one", async () => {
    expect((await share(invoice({ customer }))).boxes[1]).toEqual(["بيانات العميل", "العميل: المشتري"]);
    const both = await share(invoice({ customer }), { lang: "both" });
    expect(both.boxes[1].at(1)).toMatch(/^العميل · Customer: .*المشتري.*Buyer Trading/);
    at.locale = "en";
    expect((await share(invoice({ customer }))).boxes[1]).toEqual(["Customer details", "Customer: Buyer Trading"]);
    expect((await inApp("sales_quote", quote({ customer }))).boxes[1]).toEqual(["Customer details", "Customer: Buyer Trading"]);
  });
  it("without one the English paper keeps the name as written", async () => {
    at.locale = "en";
    expect((await share(invoice())).boxes[1]).toEqual(["Customer details", "Customer: المشتري"]);
  });
});

describe("the branch's city, beside its address in the branch's own row", () => {
  it.each([[{ address: "شارع النيل", city: "كسلا" }, "الفرع: فرع السوق شارع النيل، كسلا"], [{ city: "كسلا" }, "الفرع: فرع السوق كسلا"], [{}, "الفرع: فرع السوق"]])("%o", async (branch, row) => {
    expect((await share(invoice({ branch }))).boxes[0].filter((r) => r.startsWith("الفرع"))).toEqual([row]);
  });
});

describe("the warehouse's address", () => {
  const warehouses = (a: string | null, b: string | null) => [{ id: "w1", code: "W1", name_ar: "المخزن الكبير", name_en: null, branch_id: B1, is_active: true, address: a }, { id: "w2", code: "W2", name_ar: "مخزن الخرطوم", name_en: null, branch_id: B2, is_active: true, address: b }];
  const transfer = async (a: string | null, b: string | null) => {
    db.tables = { ...db.tables, warehouses: warehouses(a, b), items: [{ id: "i1", code: "CEM", name_ar: "أسمنت", name_en: null, base_unit_id: "u1", track_batches: false, is_weighed: false }], units: [{ id: "u1", name_ar: "كيس", name_en: null, allows_fractions: false }],
      stock_transfers: [{ id: D, number: "TRF-9", status: "sent", source_warehouse_id: "w1", dest_warehouse_id: "w2", source_branch_id: B1, dest_branch_id: B2, note: null, auto_receive: false, created_at: "2026-12-01T08:00:00Z", sent_at: "2026-12-02T08:00:00Z", doc_date: "2026-12-03" }],
      stock_transfer_lines: [{ id: "1", transfer_id: D, line_no: 1, item_id: "i1", unit_id: "u1", factor: 1, qty: 40, base_qty: 40, batch_id: null, note: null }] };
    db.rpc.stock_transfer_destinations = [];
    return (await paperOf(await route(TransferPage, { companyId: C, id: D }))).boxes[1];
  };
  it("a transfer: from which address, and where to deliver; the one that is missing has no row", async () => {
    const names = ["بيانات المخزنين", "من: المخزن الكبير — الفرع الرئيسي", "إلى: مخزن الخرطوم — فرع الخرطوم"];
    const both = await transfer("المنطقة الصناعية", "سوبا");
    expect([...both].sort()).toEqual([...names, "عنوان المصدر: المنطقة الصناعية", "مكان التسليم: سوبا"].sort());
    expect([...(await transfer(null, "سوبا"))].sort()).toEqual([...names, "مكان التسليم: سوبا"].sort());
    expect(await transfer(null, null)).toEqual(names);
  });
  const orderDoc = (delivery?: object) => ({ type: "purchase_order", company, branch: null, supplier: { name: "المورد" }, lines: [{ ...lines[0] }],
    document: { number: "PO-1", date: "2026-12-05", expected_date: null, status: "sent", notes: null, ...(delivery ? { delivery } : {}) } });
  it("a purchase order's link: the place of delivery, only when there is one", async () => {
    expect((await share(orderDoc({ name_ar: "المخزن الكبير", name_en: "Main store", address: "سوبا" }))).boxes[0]).toContain("مكان التسليم: المخزن الكبير — سوبا");
    expect((await share(orderDoc())).boxes.flat().join("|")).not.toContain("مكان التسليم");
  });
  it("a purchase order in the app", async () => {
    const order = async (address: string | null) => {
      db.tables = { ...db.tables, suppliers: [{ id: "s1", name: "المورد", is_active: true, payment_terms_days: 0 }], items: [{ id: "i1", code: "CEM", name_ar: "أسمنت", track_batches: false }], units: [{ id: "u1", name_ar: "كيس" }], warehouses: warehouses(address, null),
        purchase_orders: [{ id: D, number: "PO-9", status: "sent", source: "manual", supplier_id: "s1", order_date: "2026-12-05", expected_date: null, currency: "SDG", warehouse_id: "w1", branch_id: B1, notes: null, close_reason: null, party_snapshot: null, seller_snapshot: null }],
        purchase_order_lines: [{ id: "ol", order_id: D, line_no: 1, item_id: "i1", unit_id: "u1", qty: 41, factor: 1, unit_cost: 8123, received_qty: 0, note: null }] };
      return (await paperOf(await route(OrderPage, { companyId: C, id: D }))).boxes.flat().filter((r) => r.startsWith("مكان التسليم"));
    };
    expect(await order("سوبا")).toEqual(["مكان التسليم: سوبا"]);
    expect(await order(null)).toEqual([]);
  });
});

describe("a voucher whose party is no customer, supplier or employee", () => {
  const row = { id: D, number: "PAY-3", type: "payment", status: "posted", voucher_date: "2026-12-12", branch_id: B1, cash_account_id: "x1", to_cash_account_id: null, counter_account_id: "a1", party_type: null, counterparty_name: "بدر الدين صالح",
    currency: "SDG", amount: 1500, reference: "TRX-5", notes: "أجرة ترحيل", exchange_rate: null, cancel_reason: null, seller_snapshot: null, posted_at: "x", created_at: "x" };
  const open = (over: object = {}) => {
    db.tables = { ...db.tables, vouchers: [{ ...row, ...over }], branches: [{ id: B1, name_ar: "الفرع الرئيسي", name_en: null, address: "شارع النيل", city: "كسلا", phone: "0922 2" }], cash_accounts: [{ id: "x1", name: "الخزينة" }, { id: "x2", name: "بنك الخرطوم" }],
      accounts: [{ id: "a1", code: "2122", name_ar: "أمانات الغير", name_en: null, type: "liability", is_group: false, is_active: true, parent_id: null }, { id: "a2", code: "5222", name_ar: "الكهرباء والمياه", name_en: null, type: "expense", is_group: false, is_active: true, parent_id: null }] };
    return route(VoucherPage, { companyId: C, id: D });
  };
  const paper = async (over?: object) => paperOf(await open(over));
  it("a payment: his name in the payee's box, and every other field in its own place", async () => {
    expect(await paper()).toEqual({
      company: ["شركة البائع", "الرقم الضريبي: TAX-1"], title: "سند صرف PAY-3", status: "مرحّل", mark: null, notice: null, amount: "1,500 ج.س", tables: {}, totals: {},
      boxes: [["بيانات السند", "الرقم: PAY-3", "التاريخ: 12/12/2026", "المرجع: TRX-5", "الفرع: الفرع الرئيسي شارع النيل، كسلا 0922 2", "الحالة: مرحّل"], ["بيانات المستفيد", "دُفع إلى: بدر الدين صالح", "الصندوق أو البنك: الخزينة"]],
      facts: { "الحساب": "أمانات الغير" }, words: ["المبلغ كتابةً: فقط ألف وخمسمائة جنيه سوداني لا غير"], notes: ["ملاحظات أجرة ترحيل"], trail: [], signs: ["أمين الصندوق", "المحاسب", "المستلم"],
    });
  });
  it("a receipt names the payer, an expense its type; a cancelled one is marked, with why", async () => {
    expect(await paper({ type: "receipt" })).toMatchObject({ title: "سند قبض PAY-3", boxes: [expect.anything(), ["بيانات الدافع", "استُلم من: بدر الدين صالح", "الصندوق أو البنك: الخزينة"]], signs: ["أمين الصندوق", "المحاسب", "الدافع"] });
    expect(await paper({ type: "expense", counter_account_id: "a2" })).toMatchObject({ title: "سند مصروف PAY-3", facts: { "نوع المصروف": "كهرباء" }, boxes: [expect.anything(), ["بيانات المستفيد", "دُفع إلى: بدر الدين صالح", "الصندوق أو البنك: الخزينة"]] });
    const off = await paper({ status: "cancelled", cancel_reason: "كُتب مرتين" });
    expect(off.mark).toBeTruthy();
    expect(off.notice).toContain("كُتب مرتين");
  });
  it("no name: no row for it; a transfer names its two boxes", async () => {
    expect((await paper({ counterparty_name: null })).boxes[1]).toEqual(["بيانات المستفيد", "الصندوق أو البنك: الخزينة"]);
    expect((await paper({ type: "transfer", counterparty_name: null, to_cash_account_id: "x2", counter_account_id: null })).boxes[1]).toEqual(["بيانات الخزينتين", "من خزينة: الخزينة", "إلى خزينة: بنك الخرطوم"]);
  });
  it("the issuing branch: only what it has; a branch the member does not see has no row", async () => {
    const branchRow = async (branches: object[]) => { await open(); db.tables.branches = branches as typeof db.tables.branches; return paperOf(await route(VoucherPage, { companyId: C, id: D })).boxes[0].filter((r) => r.startsWith("الفرع")); };
    const b = { id: B1, name_ar: "الفرع الرئيسي", name_en: null, address: null, city: null, phone: null };
    expect(await branchRow([b])).toEqual(["الفرع: الفرع الرئيسي"]);
    expect(await branchRow([{ ...b, address: "شارع النيل" }])).toEqual(["الفرع: الفرع الرئيسي شارع النيل"]);
    expect(await branchRow([{ ...b, city: "كسلا" }])).toEqual(["الفرع: الفرع الرئيسي كسلا"]);
    expect(await branchRow([])).toEqual([]);
  });
  it("who records expenses only opens an expense, never another voucher", async () => {
    at.shell = { ...sampleShell, can: { expense: true } };
    expect((await open({ type: "expense", counter_account_id: "a2" })).errors).toEqual([]);
    expect((await open()).errors).toEqual(["not found"]);
  });
});
