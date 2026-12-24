import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";
import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import { ok } from "@/lib/actions/result";
import type { ArAging, CustomerListRow, CustomerStatement, ItemProfitability, SalesSummary } from "@/types/sales";

// The Excel (CSV) export of the sales screens: the same permission and the same service call as the page, the cost columns of the
// profitability only for a member holding inventory.cost.view, the current branch kept, formula-safe cells, a BOM and an ASCII file name.
const svc = vi.hoisted(() => ({
  currentUserId: vi.fn(), salesSummary: vi.fn(), itemProfitability: vi.fn(), arAgingResult: vi.fn(), customer: vi.fn(), statement: vi.fn(), customerListAll: vi.fn(), invoicesAll: vi.fn(), quotesAll: vi.fn(), shellData: vi.fn(),
}));
vi.mock("@/features/sales/service", () => ({ salesService: svc }));
const cats = vi.hoisted(() => ({ categories: vi.fn() }));
vi.mock("@/features/parties/service", () => ({ partiesService: cats }));
vi.mock("@/features/platform/service", () => ({ platformService: { shellData: svc.shellData } }));
vi.mock("next-intl/server", () => ({
  getLocale: async () => "ar",
  getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }),
}));

import { GET } from "../route";

const C = "cccccccc-0000-4000-8000-000000000001";
const B1 = "11111111-1111-4111-8111-111111111111";
const B2 = "22222222-2222-4222-8222-222222222222";
const CUST = "dddddddd-0000-4000-8000-000000000001";
const shell = (o: { branches?: string[]; can?: Record<string, boolean> } = {}) => ({
  company: { id: C, name: "بقالة الأمل" }, allBranches: !o.branches,
  branches: (o.branches ?? [B1, B2]).map((id) => ({ id, nameAr: id, nameEn: null, isActive: true })),
  can: { salesPost: true, reports: true, costView: true, customersView: true, ...o.can },
});
const get = (kind: string, qs: string) => GET(new NextRequest(`https://app.example/api/sales/export/${kind}?${qs}`), { params: Promise.resolve({ kind }) } as never);
const lines = (text: string) => text.replace(/^\uFEFF/, "").split("\r\n");
const body = async (res: Response) => new TextDecoder("utf-8", { ignoreBOM: true }).decode(await res.arrayBuffer());

const summary = (rows: SalesSummary["rows"] = [{ key: "2026-12-01", label: "2026-12-01", invoices: 2, sales: 1500.5, returns: 100, net: 1400.5 }]): SalesSummary => ({
  from: "2026-12-01", to: "2026-12-20", group_by: "day", rows, totals: { invoices: 2, sales: 1500.5, returns: 100, net: 1400.5 }, truncated: false,
});
const profit = (withCost = true): ItemProfitability => ({
  from: "2026-12-01", to: "2026-12-20", truncated: false,
  rows: [{ key: "i1", code: "00123", label: "سكر", qty: 10, sales: 500, ...(withCost ? { cost: 400, margin: 100, margin_pct: 20 } : {}) } as ItemProfitability["rows"][number]],
  totals: { sales: 500, cost: 400, margin: 100, margin_pct: 20 },
});
const aging = (): ArAging => ({
  as_of: "2026-12-20", branch_scoped: false, truncated: false, totals: [],
  rows: [
    { customer_id: CUST, code: "00123", name: "=HYPERLINK(\"x\")", currency: "SDG", balance: 5000, not_due: 1000, d0_30: 2000, d31_60: 1000, d61_90: 500, d90_plus: 500, overdue: 4000, credit: 0 },
    { customer_id: "c2", code: "C2", name: "مسدِّد", currency: "USD", balance: 0, not_due: 0, d0_30: 0, d31_60: 0, d61_90: 0, d90_plus: 0, overdue: 0, credit: 10 },
  ],
});
const statement = (): CustomerStatement => ({
  customer: { id: CUST, code: "00123", name: "عميل", currency: "SDG" }, from: "2026-12-01", to: "2026-12-20", currency: "SDG", opening_balance: 100,
  rows: [
    { entry_id: "e1", number: "INV-1", entry_date: "2026-12-02", line_no: 1, source_type: "sales_invoice", description: null, memo: null, debit: 900, credit: 0, balance: 1000 },
    { entry_id: "e2", number: "RC-1", entry_date: "2026-12-05", line_no: 1, source_type: "voucher", description: "دفعة", memo: null, debit: 0, credit: 250.5, balance: 749.5 },
  ],
  totals: { debit: 900, credit: 250.5 }, closing_balance: 749.5, truncated: false, branch_scoped: false,
});

const CAT = "99999999-0000-4000-8000-000000000001";
const customer = (over: Partial<CustomerListRow> = {}): CustomerListRow & { nationalId: string; national_id: string } => ({
  id: CUST, code: "00123", name: "محمد أحمد", phone: "0912345678", currency: "SDG", isCash: false, priceListId: null, isActive: true, creditLimit: "1000000",
  allBranches: true, branchIds: [], customerType: "individual", taxNumber: null, commercialRegistration: null, city: null, categoryId: null, phone2: null, whatsapp: null, nameEn: null,
  // a row must never carry an identity number into the file even if some read one day put it there
  nationalId: "112233445566", national_id: "112233445566", ...over,
});

beforeEach(() => {
  vi.resetAllMocks();
  cats.categories.mockResolvedValue([{ id: CAT, kind: "customer", nameAr: "تجزئة", nameEn: "Retail", isActive: true }]);
  svc.currentUserId.mockResolvedValue("u1");
  svc.shellData.mockResolvedValue(shell());
  svc.salesSummary.mockResolvedValue(ok(summary()));
  svc.itemProfitability.mockResolvedValue(ok(profit()));
  svc.arAgingResult.mockResolvedValue(ok(aging()));
  svc.customer.mockResolvedValue({ id: CUST, code: "00123", name: "عميل" });
  svc.statement.mockResolvedValue(ok(statement()));
  svc.customerListAll.mockResolvedValue({ rows: [customer(), customer({ id: "c2", code: "C2", name: "شركة النيل", customerType: "company", taxNumber: "0300777", commercialRegistration: "00045", phone: null, creditLimit: null, isActive: false })], cut: false });
});

describe("GET /api/sales/export/<kind>: who may download", () => {
  it("refuses a bad request, a signed-out caller and a non-member, each with its own status, before any read", async () => {
    expect((await get("nope", `company=${C}`)).status).toBe(400);
    expect((await get("summary", `company=x`)).status).toBe(400);
    svc.currentUserId.mockResolvedValueOnce(null);
    expect((await get("summary", `company=${C}`)).status).toBe(401);
    svc.shellData.mockResolvedValueOnce(null);
    expect((await get("ar-aging", `company=${C}`)).status).toBe(403);
    expect(svc.salesSummary).not.toHaveBeenCalled();
    expect(svc.arAgingResult).not.toHaveBeenCalled();
  });
  it("gives no file to a member without the page's right: no summary without sales.post or reports, no debts or statement without sales.customers.view", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { salesPost: false, reports: false } }));
    expect((await get("summary", `company=${C}`)).status).toBe(403);
    svc.shellData.mockResolvedValue(shell({ can: { customersView: false } }));
    const res = await get("ar-aging", `company=${C}`);
    expect(res.status).toBe(403);
    expect(res.headers.get("cache-control")).toBe("private, no-store");
    expect(res.headers.get("content-type")).toMatch(/json/);
    expect((await get("statement", `company=${C}&customer=${CUST}`)).status).toBe(403);
    expect(svc.salesSummary).not.toHaveBeenCalled();
    expect(svc.arAgingResult).not.toHaveBeenCalled();
    expect(svc.statement).not.toHaveBeenCalled();
  });
  it("passes on the RPC's own refusal: 403 for a permission, 429 for the rate limit", async () => {
    svc.arAgingResult.mockResolvedValueOnce({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect((await get("ar-aging", `company=${C}`)).status).toBe(403);
    svc.salesSummary.mockResolvedValueOnce({ ok: false, code: "RATE_LIMITED" });
    expect((await get("summary", `company=${C}`)).status).toBe(429);
  });
});

describe("summary", () => {
  it("the page's table: the group, the page's headers, the totals line; BOM, CRLF and an ASCII file name with the day", async () => {
    const res = await get("summary", `company=${C}&group=day`);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("text/csv; charset=utf-8");
    expect(res.headers.get("content-disposition")).toMatch(/^attachment; filename="sales-day-\d{4}-\d{2}-\d{2}\.csv"$/);
    const text = await body(res);
    expect(text.charCodeAt(0)).toBe(0xfeff);
    expect(text).toBe("\uFEFFاليوم,الفواتير,المبيعات,المرتجعات,الصافي\r\n2026-12-01,2,1500.5,100,1400.5\r\nالمجموع,2,1500.5,100,1400.5\r\n");
  });
  it("carries no cost word and no cost number, and an item report adds its quantity column", async () => {
    svc.salesSummary.mockResolvedValue(ok({ ...summary([{ key: "i1", label: "سكر", code: "00123", qty: 3, invoices: 1, sales: 30, returns: 0, net: 30 }]), group_by: "item" }));
    const text = await body(await get("summary", `company=${C}&group=item`));
    expect(lines(text)[0]).toBe("الصنف,الكمية,الفواتير,المبيعات,المرتجعات,الصافي");
    expect(text).not.toMatch(/التكلفة|الربح/);
    expect(text).toContain("سكر (00123),3,1,30,0,30");
  });
  it("a typed label that Excel would run as a formula is text, and a negative net stays a number", async () => {
    svc.salesSummary.mockResolvedValue(ok(summary([{ key: "x", label: "=1+1", invoices: 1, sales: 0, returns: 10, net: -10 }])));
    const text = await body(await get("summary", `company=${C}&group=customer`));
    expect(text).toContain("\r\n'=1+1,1,0,10,-10\r\n");
  });
  it("keeps the shell's current branch, and only a branch of the member's own list", async () => {
    await get("summary", `company=${C}&group=day&branch=${B1}&from=2026-12-01&to=2026-12-10`);
    expect(svc.salesSummary).toHaveBeenLastCalledWith(C, "day", { from: "2026-12-01", to: "2026-12-10", branchIds: [B1] });
    // a member limited to B1: B2 is not his, so it is ignored and the RPC scopes the call to his branches itself
    svc.shellData.mockResolvedValue(shell({ branches: [B1] }));
    await get("summary", `company=${C}&group=day&branch=${B2}`);
    expect(svc.salesSummary).toHaveBeenLastCalledWith(C, "day", { from: undefined, to: undefined });
  });
  it("refuses a group or a date that is not one, naming the field", async () => {
    const g = await get("summary", `company=${C}&group=nope`);
    expect(g.status).toBe(400);
    expect(await g.json()).toMatchObject({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "group", code: "invalid" }] } });
    expect((await get("summary", `company=${C}&from=12/01/2026`)).status).toBe(400);
    expect(svc.salesSummary).not.toHaveBeenCalled();
  });
  it("a cut report ends with the line that says to narrow the filter", async () => {
    svc.salesSummary.mockResolvedValue(ok({ ...summary(), truncated: true }));
    const text = await body(await get("summary", `company=${C}&group=day`));
    expect(text.trimEnd().split("\r\n").pop()).toMatch(/ضيّق الفترة/);
  });
});

describe("profitability (cost)", () => {
  it("is refused without inventory.cost.view, even to a member who holds reports.profit.view: no file, no read", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { costView: false } }));
    const res = await get("summary", `company=${C}&group=profit`);
    expect(res.status).toBe(403);
    expect(await res.json()).toMatchObject({ code: "INSUFFICIENT_PERMISSION", detail: { code: "cost_restricted" } });
    expect(svc.itemProfitability).not.toHaveBeenCalled();
    svc.shellData.mockResolvedValue(shell({ can: { reports: false, costView: true } }));
    expect((await get("summary", `company=${C}&group=profit`)).status).toBe(403);
  });
  it("has the cost, the margin and its percentage for a member who holds both rights", async () => {
    const text = await body(await get("summary", `company=${C}&group=profit`));
    expect(lines(text)[0]).toBe("البند,الكمية,المبيعات,التكلفة,الربح,نسبة الربح");
    expect(text).toContain("سكر (00123),10,500,400,100,20\r\n");
  });
  it("drops the cost columns when the answer did not carry them, whatever the shell says", async () => {
    svc.itemProfitability.mockResolvedValue(ok(profit(false)));
    const text = await body(await get("summary", `company=${C}&group=profit`));
    expect(lines(text)[0]).toBe("البند,الكمية,المبيعات");
    expect(text).not.toMatch(/التكلفة|الربح|400/);
  });
});

describe("ar-aging", () => {
  it("lists the debtors the page lists, each with his currency and buckets; the code keeps its zeros; a typed name is text", async () => {
    const text = await body(await get("ar-aging", `company=${C}`));
    expect(lines(text)[0]).toBe("الرمز,العميل,العملة,عليه,لم يحِن أجلها,1–30,31–60,61–90,أكثر من 90,متأخر");
    expect(lines(text)[1]).toBe('="00123","\'=HYPERLINK(""x"")",SDG,5000,1000,2000,1000,500,500,4000');
    expect(text).not.toContain("مسدِّد"); // a customer with nothing owed is not on the page
  });
  it("says so when the aging was cut", async () => {
    svc.arAgingResult.mockResolvedValue(ok({ ...aging(), truncated: true }));
    expect(await body(await get("ar-aging", `company=${C}`))).toMatch(/تظهر أول 2 عميلاً/);
  });
});

describe("statement", () => {
  it("needs a customer id, and answers not found for one the member cannot read", async () => {
    expect((await get("statement", `company=${C}&customer=x`)).status).toBe(400);
    svc.customer.mockResolvedValueOnce(null);
    expect((await get("statement", `company=${C}&customer=${CUST}`)).status).toBe(404);
  });
  it("the ledger: opening line, the movements with their sides, the closing line; every figure a number", async () => {
    const res = await get("statement", `company=${C}&customer=${CUST}&from=2026-12-01&to=2026-12-20`);
    expect(svc.statement).toHaveBeenCalledWith(C, CUST, "2026-12-01", "2026-12-20");
    expect(res.headers.get("content-disposition")).toMatch(/filename="sales-statement-/);
    const l = lines(await body(res));
    expect(l[0]).toBe("التاريخ,المستند,البيان,عليه,له,الرصيد");
    expect(l[1]).toBe('2026-12-01,="00123",عميل — رصيد أول المدة,,,100');
    expect(l[2]).toBe("2026-12-02,فاتورة INV-1,,900,,1000");
    expect(l[3]).toBe("2026-12-05,سند RC-1,دفعة,,250.5,749.5");
    expect(l[4]).toBe("2026-12-20,,الرصيد الختامي,900,250.5,749.5");
    expect(l).toHaveLength(6); // (the last is the empty piece after the final CRLF) a whole-account statement has no note under it
  });
  it("a member of some branches only gets the note under the file: the closing balance is theirs, not the whole account", async () => {
    svc.statement.mockResolvedValueOnce(ok({ ...statement(), branch_scoped: true }));
    const l = lines(await body(await get("statement", `company=${C}&customer=${CUST}`)));
    expect(l).toHaveLength(7);
    expect(l[5]).toContain("فروعك");
  });
});

describe("customers (the list)", () => {
  it("the page's list with the legal numbers; the phone, the code and the numbers keep their zeros; no national ID anywhere", async () => {
    svc.arAgingResult.mockResolvedValue(ok(aging()));
    const res = await get("customers", `company=${C}`);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-disposition")).toMatch(/filename="sales-customers-\d{4}-\d{2}-\d{2}\.csv"/);
    const text = await body(res);
    const l = lines(text);
    expect(l[0]).toBe("الرمز,اسم العميل,النوع,رقم الهاتف,الرقم الضريبي,السجل التجاري,العملة,حد الدين,عليه,الحالة,المدينة أو المنطقة,التصنيف,هاتف ثانٍ,رقم واتساب,الاسم بالإنجليزية");
    expect(l[1]).toBe('="00123",محمد أحمد,فرد,="0912345678",,,SDG,1000000,5000,نشط,,,,,');
    expect(l[2]).toBe('C2,شركة النيل,شركة أو مؤسسة,,="0300777",="00045",SDG,,,موقوف,,,,,');
    for (const gone of ["112233445566", "nationalId", "national_id", "الرقم الوطني", "iban", "bank"]) expect(text).not.toContain(gone);
  });
  it("T009: the city, category name, second phone, WhatsApp and English name beside the customer; never the passport number; the filters reach the read", async () => {
    svc.customerListAll.mockResolvedValue({ rows: [{ ...customer({ city: "بحري", categoryId: CAT, phone2: "0100", whatsapp: "0111", nameEn: "Mohamed" }), passportNo: "P7654321", passport_no: "P7654321" }], cut: false });
    const text = await body(await get("customers", `company=${C}&city=%D8%A8%D8%AD%D8%B1%D9%8A&category=${CAT}`));
    expect(lines(text)[1].endsWith(',نشط,بحري,تجزئة,="0100",="0111",Mohamed')).toBe(true);
    expect(text).not.toContain("P7654321");
    expect(svc.customerListAll).toHaveBeenLastCalledWith(C, { q: "", status: "active", branchId: null, city: "بحري", categoryId: CAT });
    expect((await get("customers", `company=${C}&category=x`)).status).toBe(400);
    await get("ar-aging", `company=${C}&city=%D8%A8%D8%AD%D8%B1%D9%8A&category=${CAT}`);
    expect(svc.arAgingResult).toHaveBeenLastCalledWith(C, null, { city: "بحري", categoryId: CAT });
    await get("summary", `company=${C}&group=customer&category=${CAT}`);
    expect(svc.salesSummary).toHaveBeenLastCalledWith(C, "customer", { from: undefined, to: undefined }, CAT);
  });
  it("keeps the search, the status and the shell's branch (his own only) in the read", async () => {
    await get("customers", `company=${C}&q=%20%D9%85%D8%AD%D9%85%D8%AF%20&status=all&branch=${B1}`);
    expect(svc.customerListAll).toHaveBeenLastCalledWith(C, { q: "محمد", status: "all", branchId: B1 });
    svc.shellData.mockResolvedValue(shell({ branches: [B1] }));
    await get("customers", `company=${C}&branch=${B2}`);
    expect(svc.customerListAll).toHaveBeenLastCalledWith(C, { q: "", status: "active", branchId: null });
    expect((await get("customers", `company=${C}&status=gone`)).status).toBe(400);
  });
  it("narrowed to a branch, the file says its balances are of all his branches; whole, it adds nothing", async () => {
    const last = async (qs: string) => lines(await body(await get("customers", `company=${C}${qs}`))).filter(Boolean).at(-1)!;
    expect(await last(`&branch=${B1}`)).toContain(`عمود الرصيد يشمل كل الفروع، لا ${B1} وحده`);
    expect(await last("")).not.toContain("عمود الرصيد");
  });
  it("a member who manages customers but may not view them gets the list without the balance column, and the aging is never read", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { customersView: false, customersManage: true } }));
    const l = lines(await body(await get("customers", `company=${C}`)));
    expect(svc.arAgingResult).not.toHaveBeenCalled();
    expect(l[0]).toBe("الرمز,اسم العميل,النوع,رقم الهاتف,الرقم الضريبي,السجل التجاري,العملة,حد الدين,الحالة,المدينة أو المنطقة,التصنيف,هاتف ثانٍ,رقم واتساب,الاسم بالإنجليزية");
    expect(l[1]).toBe('="00123",محمد أحمد,فرد,="0912345678",,,SDG,1000000,نشط,,,,,');
  });
  it("a member with neither right gets no file", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { customersView: false, customersManage: false } }));
    expect((await get("customers", `company=${C}`)).status).toBe(403);
    expect(svc.customerListAll).not.toHaveBeenCalled();
  });
  it("a balance read that failed leaves the column out (as the page), and a cut list says to narrow the filter", async () => {
    svc.arAgingResult.mockResolvedValue({ ok: false, code: "RATE_LIMITED" });
    svc.customerListAll.mockResolvedValue({ rows: [customer()], cut: true });
    const l = lines(await body(await get("customers", `company=${C}`))).filter((x) => x !== "");
    expect(l[0]).not.toContain("عليه,");
    expect(l.at(-1)).toMatch(/^قُطع هذا الملف عند 10,?000 سطر\. ضيّق المرشّح/);
  });
  it("says so when the balances were read for the first debtors only", async () => {
    svc.arAgingResult.mockResolvedValue(ok({ ...aging(), truncated: true }));
    expect(await body(await get("customers", `company=${C}`))).toMatch(/قرأنا أرصدة أول 2 عميلاً/);
  });
});

describe("invoices and quotes (T009: the two lists)", () => {
  const invoice = { id: "i", number: "INV-1", date: "2026-12-01", status: "posted", customerId: CUST, customerName: "عميل", currency: "SDG", total: "25", openAmount: "5", origin: "backoffice", customerPoNumber: "00123" };
  const quote = { id: "q", number: "QT-1", date: "2026-12-01", validUntil: null, status: "sent", customerId: CUST, customerName: "عميل", currency: "SDG", total: "25", expired: false, customerPoNumber: "PO-1" };
  beforeEach(() => { svc.invoicesAll.mockResolvedValue({ rows: [invoice], cut: false }); svc.quotesAll.mockResolvedValue({ rows: [quote], cut: false }); });
  it("need the right to write or post invoices, as the pages; the drafts tab only for who writes", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { salesPost: false, salesCreate: false } }));
    for (const k of ["invoices", "quotes"]) expect((await get(k, `company=${C}`)).status).toBe(403);
    expect(svc.invoicesAll).not.toHaveBeenCalled();
    svc.shellData.mockResolvedValue(shell({ can: { salesPost: true, salesCreate: false } }));
    await get("invoices", `company=${C}&tab=drafts`);
    expect(svc.invoicesAll).toHaveBeenLastCalledWith(C, { branchId: null });
  });
  it("the search, the tab and the branch of the page; the order number keeps its zeros", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { salesCreate: true } }));
    const l = lines(await body(await get("invoices", `company=${C}&q=%20PO%20&tab=drafts&branch=${B1}`)));
    expect(svc.invoicesAll).toHaveBeenLastCalledWith(C, { branchId: B1, q: "PO", status: "draft" });
    expect(l[0]).toBe("الرقم,التاريخ,العميل,رقم أمر شراء العميل,العملة,الإجمالي,المتبقي,الحالة");
    expect(l[1]).toMatch(/^INV-1,2026-12-01,عميل,="00123",SDG,25,5,/);
    expect(await body(await get("quotes", `company=${C}&status=sent`))).toContain("QT-1,2026-12-01,,عميل,PO-1,SDG,25,أُرسل");
    expect(svc.quotesAll).toHaveBeenLastCalledWith(C, { branchId: null, status: "sent" });
    expect((await get("quotes", `company=${C}&status=gone`)).status).toBe(400);
  });
});
