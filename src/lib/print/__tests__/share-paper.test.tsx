import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/anon", async () => (await import("./paper")).mocks.supabase);
vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("next/server", async (real) => ({ ...(await real<object>()), connection: async () => {} }));

import SharePage from "@/app/share/[token]/page";
import { at, db, paperOf, reset, route } from "./paper";

// What a customer, a supplier or an employee prints from a share link: the answer of public_document_view, through the page, to the sheet. Every
// field holds another value, so a total, a date or a number that comes from the wrong field shows. The whole paper is compared, not a part.
beforeEach(reset);
const share = async (doc: unknown, query: Record<string, string> = {}) => { db.rpc.public_document_view = doc; return paperOf(await route(SharePage, { token: "t" }, query)); };

const company = { name: "الاسم التجاري", legal_name: "شركة البائع", name_en: "Seller Co", tax_number: "TAX-SELLER", commercial_registration: "CR-SELLER", address: "شارع 1", city: "بحري", country: "السودان", phone: "0911 1", email: "seller@x.test" };
const branch = { name_ar: "فرع السوق", name_en: "Market", address: "السوق", phone: "0922 2" };
const LETTERHEAD = ["شركة البائع", "Seller Co", "الرقم الضريبي: TAX-SELLER", "السجل التجاري: CR-SELLER", "شارع 1، بحري، السودان", "0911 1", "seller@x.test"];
const BRANCH = "الفرع: فرع السوق السوق 0922 2";
const lines = [
  { line_no: 1, item_name_ar: "أسمنت", item_name_en: "Cement", unit_name_ar: "كيس", unit_name_en: "bag", qty: 3, unit_price: 111.5, discount: 21.25, tax_amount: 31.75, line_total: 345 },
  { line_no: 2, item_name_ar: "حديد", item_name_en: null, unit_name_ar: "طن", unit_name_en: null, qty: 1.5, unit_price: 2222, discount: 0, tax_amount: 41, line_total: 3374.01 },
];
const LINES = ["# | الصنف | الكمية | السعر | الخصم | الضريبة | الإجمالي", "1 | أسمنت — كيس | 3 | 111.5 | 21.25 | 31.75 | 345", "2 | حديد — طن | 1.5 | 2,222 | 0 | 41 | 3,374.01"];
const invoice = (over = {}) => ({
  type: "sales_invoice", company, branch, customer: { name: "المشتري", tax_number: "TAX-BUYER", commercial_registration: "CR-BUYER" },
  document: { number: "INV-1", date: "2026-12-01", due_date: "2026-12-31", status: "posted", currency: "SDG", subtotal: 5001, discount_total: 602, tax_total: 703, total: 5102, paid_amount: 1104, balance_due: 3998,
    open_amount: 2905, change_amount: 6, notes: "ملاحظة الفاتورة", ...over },
  lines, payments: [{ method: "cash", currency: "SDG", amount: 1000, change_amount: 0 }, { method: "cash_usd", currency: "USD", amount: 0.5, change_amount: 0 }],
});
const quote = (over = {}) => ({ type: "sales_quote", company, branch, customer: { name: "المشتري" }, lines,
  document: { number: "QT-1", date: "2026-12-02", valid_until: "2026-12-16", expired: false, status: "sent", currency: "SDG", subtotal: 5001, discount_total: 602, tax_total: 703, total: 5102, notes: "ملاحظة العرض", ...over } });

describe("a sales invoice", () => {
  it("holds every stored figure, date, name and number in its own place", async () => {
    expect(await share(invoice())).toEqual({
      company: LETTERHEAD, title: "فاتورة مبيعات INV-1", status: null, mark: null, notice: null, amount: null, facts: {},
      boxes: [
        ["بيانات الفاتورة", "الرقم: INV-1", "التاريخ: 01/12/2026", "تاريخ الاستحقاق: 31/12/2026", "العملة: ج.س", BRANCH],
        ["بيانات العميل", "العميل: المشتري", "الرقم الضريبي للعميل: TAX-BUYER", "السجل التجاري للعميل: CR-BUYER"],
      ],
      tables: { "أصناف المستند": LINES, "الدفعات": ["طريقة الدفع | المبلغ", "نقداً | 1,000 ج.س", "نقداً بالدولار | 0.50 $"] },
      // 5,001 - 602 + 703 = 5,102; 1,104 at the sale + 1,093 since + 2,905 still owed = 5,102 (3,998 was the credit part at the sale)
      totals: { "المجموع": "5,001 ج.س", "الخصم": "602 ج.س", "الضريبة": "703 ج.س", "الإجمالي": "5,102 ج.س", "المدفوع": "1,104 ج.س", "الباقي المردود": "6 ج.س", "حُصّل بعد البيع": "1,093 ج.س", "المتبقي على العميل": "2,905 ج.س" },
      words: ["المبلغ كتابةً: فقط خمسة آلاف ومائة جنيه سوداني وجنيهان لا غير"], notes: ["ملاحظات ملاحظة الفاتورة"], trail: [], signs: ["المستلم", "البائع"],
    });
  });
  it("cancelled: marked on every sheet, says so under the head, and nothing counts as collected since", async () => {
    const p = await share(invoice({ status: "cancelled", open_amount: 0 }));
    expect(p).toMatchObject({ status: "ملغى", mark: "ملغى" });
    expect(p.notice).toMatch(/^ملغى — /);
    expect(p.totals).not.toHaveProperty("حُصّل بعد البيع");
  });
  it("in English: the code of the currency, English item names, the same figures; in both languages: each label twice, the Arabic form", async () => {
    at.locale = "en";
    const p = await share(invoice({ currency: "USD" }));
    expect(p.boxes).toEqual([["Invoice details", "Number: INV-1", "Date: 01/12/2026", "Due date: 31/12/2026", "Currency: USD", "Branch: Market السوق 0922 2"],
      ["Customer details", "Customer: المشتري", "Customer's tax number: TAX-BUYER", "Customer's commercial registration: CR-BUYER"]]);
    expect(p.totals).toMatchObject({ Subtotal: "5,001.00 USD", Total: "5,102.00 USD" });
    expect(p.words).toEqual(["Amount in words: Five thousand one hundred two US dollars only"]);
    expect(p.tables[Object.keys(p.tables)[0]][1]).toContain("Cement — bag");
    at.locale = "ar";
    const both = await share(invoice(), { lang: "both" });
    expect(both.totals).toMatchObject({ "الإجمالي · Total": "5,102 ج.س" });
    expect(both.boxes[0].slice(0, 2)).toEqual(["بيانات الفاتورة · Invoice details", "الرقم · Number: INV-1"]);
    expect(both.words).toHaveLength(2);
  });
});

describe("the customer's phone and address, on an invoice and a quote (T8-4)", () => {
  it("one row for each that is written, in his box, in either language", async () => {
    const contact = { phone: "0912 3", address: "حي النيل" };
    expect((await share({ ...invoice(), customer: { ...invoice().customer, ...contact } })).boxes[1])
      .toEqual(["بيانات العميل", "العميل: المشتري", "الرقم الضريبي للعميل: TAX-BUYER", "السجل التجاري للعميل: CR-BUYER", "الهاتف: 0912 3", "العنوان: حي النيل"]);
    expect((await share({ ...quote(), customer: { name: "المشتري", ...contact } })).boxes[1]).toEqual(["بيانات العميل", "العميل: المشتري", "الهاتف: 0912 3", "العنوان: حي النيل"]);
    expect((await share({ ...quote(), customer: { name: "المشتري", address: "حي النيل" } })).boxes[1]).toEqual(["بيانات العميل", "العميل: المشتري", "العنوان: حي النيل"]);
    at.locale = "en";
    expect((await share({ ...quote(), customer: { name: "المشتري", ...contact } })).boxes[1]).toEqual(["Customer details", "Customer: المشتري", "Phone: 0912 3", "Address: حي النيل"]);
  });
  it("none written, or blank: no row at all", async () => {
    expect((await share({ ...quote(), customer: { name: "المشتري", phone: " ", address: null } })).boxes[1]).toEqual(["بيانات العميل", "العميل: المشتري"]);
  });
});

it("no customer named: one box across the page, never an empty one", async () => {
  const p = await share({ ...invoice(), customer: null });
  expect(p.boxes).toHaveLength(1);
});

describe("a quote goes to the customer by print too", () => {
  it("every figure; a draft and a sent one have no mark", async () => {
    for (const status of ["draft", "sent", "accepted"]) {
      expect(await share(quote({ status }))).toEqual({
        company: LETTERHEAD, title: "عرض سعر QT-1", status: null, mark: null, notice: null, amount: null, facts: {}, 
        boxes: [["بيانات عرض السعر", "الرقم: QT-1", "التاريخ: 02/12/2026", "صالح حتى: 16/12/2026", "العملة: ج.س", BRANCH], ["بيانات العميل", "العميل: المشتري"]],
        tables: { "أصناف المستند": LINES }, totals: { "المجموع": "5,001 ج.س", "الخصم": "602 ج.س", "الضريبة": "703 ج.س", "الإجمالي": "5,102 ج.س" },
        words: ["المبلغ كتابةً: فقط خمسة آلاف ومائة جنيه سوداني وجنيهان لا غير"], notes: ["ملاحظات ملاحظة العرض"], trail: [], signs: [],
      });
    }
    expect(db.asked.map((a) => a.name).filter((n) => n !== "public_document_view"), "a print changes no status").toEqual([]);
  });
  it.each([["draft", true], ["sent", true], ["accepted", true], ["converted", false], ["rejected", false]])("past its date, %s: expired = %s", async (status, expired) => {
    const p = await share(quote({ status, expired: true }));
    expect(p.mark === "منتهي الصلاحية").toBe(expired);
    expect(p.status).toBe(p.mark);
  });
  it("a rejected one is marked rejected, and says why it is not in force; a converted one has no mark", async () => {
    expect(await share(quote({ status: "rejected" }))).toMatchObject({ status: "مرفوض", mark: "مرفوض", notice: "هذا العرض مرفوض، فلا يُعمل به." });
    expect(await share(quote({ status: "converted", expired: true }))).toMatchObject({ status: null, mark: null, notice: null });
  });
});

it("a sales return: the original invoice, the refund and the credit apart", async () => {
  expect(await share({ type: "sales_return", company, branch, customer: { name: "المشتري" }, lines, payments: [{ method: "cash", currency: "SDG", amount: 808, change_amount: 0 }],
    document: { number: "SR-1", date: "2026-12-03", status: "posted", original_number: "INV-77", currency: "SDG", subtotal: 5001, discount_total: 602, tax_total: 703, total: 5102, cash_refund: 808, balance_credit: 4294, notes: null } })).toMatchObject({
    title: "مرتجع مبيعات SR-1", mark: null,
    boxes: [["بيانات المرتجع", "الرقم: SR-1", "التاريخ: 03/12/2026", "عن الفاتورة: INV-77", "العملة: ج.س", BRANCH], ["بيانات العميل", "العميل: المشتري"]], signs: ["المستلم", "المحاسب"],
    totals: { "المجموع": "5,001 ج.س", "الخصم": "602 ج.س", "الضريبة": "703 ج.س", "الإجمالي": "5,102 ج.س", "رُدّ نقداً": "808 ج.س", "خُصم من حساب العميل": "4,294 ج.س" },
  });
});

const receipt = (over = {}, more = {}) => ({ type: "customer_receipt", company, branch, customer: { name: "المشتري" }, lines: [], allocations: [{ number: "INV-5", currency: "SDG", amount: 611 }],
  debit_allocations: [{ kind: "opening_balance", date: "2026-10-04", reference: "OB-9", currency: "SDG", amount: 212 }], on_account: 77, ...more,
  document: { number: "RV-1", date: "2026-12-04", status: "posted", currency: "SDG", amount: 900, method: "bank", reference: "TRX-3", ...over } });
it("a receipt: the amount, what it settled one by one, what is left on the account", async () => {
  const p = await share(receipt());
  expect(p).toMatchObject({ title: "سند قبض RV-1", amount: "900 ج.س", words: ["المبلغ كتابةً: فقط تسعمائة جنيه سوداني لا غير"], mark: null, totals: {}, signs: ["أمين الصندوق", "الدافع"],
    boxes: [["بيانات السند", "الرقم: RV-1", "التاريخ: 04/12/2026", "العملة: ج.س", BRANCH], ["بيانات العميل", "العميل: المشتري", "طريقة الدفع: تحويل بنكي", "المرجع: TRX-3"]] });
  const [settled, debts] = Object.values(p.tables);
  expect(settled[1]).toBe("INV-5 | 611 ج.س");
  expect(debts[1]).toMatch(/OB-9 \| 04\/10\/2026 \| 212 ج\.س$/);
  const { html } = await route(SharePage, { token: "t" });
  expect(html).toContain("77 ج.س");
  expect(await share(receipt({ status: "cancelled" }))).toMatchObject({ mark: "ملغى" });
});

const order = (status: string) => ({ type: "purchase_order", company, branch, supplier: { name: "المورد" }, document: { number: "PO-1", date: "2026-12-05", expected_date: "2026-12-20", status, notes: "على دفعتين" },
  lines: [{ line_no: 1, item_name_ar: "أسمنت", item_name_en: null, unit_name_ar: "كيس", unit_name_en: null, qty: 40 }] });
it("a purchase order: no price at all; a draft keeps its mark, a sent one has none", async () => {
  const p = await share(order("sent"));
  expect(p).toMatchObject({ company: LETTERHEAD, title: "أمر شراء PO-1", mark: null, totals: {}, words: [], notes: ["ملاحظات على دفعتين", "الأسعار في فاتورتك؛ هذا الأمر يذكر الأصناف والكميات فقط."] });
  expect(p.boxes).toEqual([["بيانات أمر الشراء", "الرقم: PO-1", "التاريخ: 05/12/2026", "التسليم المتوقع: 20/12/2026", BRANCH], ["بيانات المورد", "المورد: المورد"]]);
  expect(Object.values(p.tables)[0][1]).toMatch(/أسمنت.*40/);
  expect((await share(order("draft"))).mark).toBe("مسودة");
  expect((await share(order("cancelled"))).mark).toBeTruthy();
});

const slip = (over = {}) => ({ type: "payslip", company, branch, employee: { name: "سارة", code: "E-7" }, lines: [{ kind: "allowance", code: "H", name_ar: "بدل سكن", amount: 81 }], adjustments: [{ kind: "bonus", amount: 45 }],
  document: { number: "PR-1", month: "2026-12", kind: "regular", status: "approved", currency: "SDG", salary_currency: "SDG", salary_basic: 9999, days_served: 29, absent_days: 1, late_minutes: 44, overtime_hours: 5,
    basic: 6000, absence: 201, late: 32, overtime: 153, allowances: 814, deductions: 125, adjustments: 46, advances: 507, net: 6148, paid_amount: 4000, ...over } });
it("a payslip: each addition and deduction with its sign, the net, what was paid and what is still owed to him", async () => {
  const p = await share(slip());
  expect(p.totals).toEqual({ "الصافي": "6,148 ج.س", "المصروف": "4,000 ج.س", "الباقي لك": "2,148 ج.س" });
  expect(p.words).toEqual(["المبلغ كتابةً: فقط ستة آلاف ومائة وثمانية وأربعون جنيهاً سودانياً لا غير"]);
  expect(p.boxes).toEqual([["بيانات القسيمة", "الشهر: 2026-12", "المسير: PR-1", BRANCH], ["بيانات الموظف", "الموظف: سارة", "الرقم: E-7"]]);
  expect(Object.values(p.facts)).toEqual(expect.arrayContaining(["29", "1", "44", "5"]));
  const [rows, parts] = Object.values(p.tables);
  expect(rows.slice(1).map((r) => r.split(" | ")[1])).toEqual(["+6,000 ج.س", "+153 ج.س", "+814 ج.س", "+46 ج.س", "−201 ج.س", "−32 ج.س", "−125 ج.س", "−507 ج.س", "6,148 ج.س"]);
  expect(parts[1]).toMatch(/^بدل سكن \| .* \| 81 ج\.س$/);
  expect((await share(slip({ paid_amount: 6148 }))).totals, "nothing owed: no such line").not.toHaveProperty("الباقي لك");
  expect((await share(slip({ salary_currency: "USD", salary_basic: 300 }))).facts).toMatchObject({ "الراتب بالدولار": "300.00 $" });
});

const statement = (over = {}) => ({ type: "customer_statement", company, branch: null, customer: { name: "المشتري" },
  document: { as_of: "2026-12-21", from: "2026-10-01", to: "2026-12-20", currency: "SDG", opening_balance: 101, closing_balance: 702, debit_total: 903, credit_total: 302, truncated: false, branch_scoped: false, ...over },
  lines: [{ date: "2026-11-05", source_type: "sales_invoice", number: "JV-1", debit: 903, credit: 0, balance: 1004 }, { date: "2026-11-06", source_type: "voucher", number: "JV-2", debit: 0, credit: 302, balance: 702 }] });
it("a statement: a frozen copy that says its day, the running balance, the totals under their columns", async () => {
  const p = await share(statement());
  expect(p.notice).toContain("21/12/2026");
  expect(p.boxes).toEqual([["بيانات الكشف", "كما في: 21/12/2026", "الفترة: 01/10/2026 — 20/12/2026", "العملة: ج.س"], ["بيانات العميل", "العميل: المشتري"]]);
  const rows = Object.values(p.tables)[0];
  expect(rows.find((r) => r.includes("JV-1"))).toMatch(/^05\/11\/2026 .*\| 903 ج\.س \| .*\| 1,004 ج\.س$/);
  expect(rows.find((r) => r.includes("JV-2"))).toMatch(/^06\/11\/2026 .*\| 302 ج\.س \| 702 ج\.س$/);
  const whole = JSON.stringify(p);
  for (const v of ["101 ج.س", "903 ج.س", "302 ج.س", "702 ج.س"]) expect(whole).toContain(v);
});
