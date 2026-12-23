import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";
import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import { ok } from "@/lib/actions/result";
import type { ApAging, SupplierRow, SupplierStatement } from "@/types/purchases";

// The Excel (CSV) export of the purchases screens: every purchase figure is cost (owner q8), so a member without inventory.cost.view gets no
// file, whatever his purchases right; the aging also needs purchases.payment.post or suppliers.manage; the current branch is kept.
const svc = vi.hoisted(() => ({ currentUserId: vi.fn(), apAgingResult: vi.fn(), supplier: vi.fn(), statement: vi.fn(), suppliersAll: vi.fn(), invoicesAll: vi.fn(), shellData: vi.fn() }));
vi.mock("@/features/purchases/service", () => ({ purchasesService: svc }));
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
const SUP = "eeeeeeee-0000-4000-8000-000000000001";
const shell = (o: { branches?: string[]; can?: Record<string, boolean> } = {}) => ({
  company: { id: C, name: "بقالة الأمل" }, allBranches: !o.branches,
  branches: (o.branches ?? [B1, B2]).map((id) => ({ id, nameAr: id, nameEn: null, isActive: true })),
  can: { purchasePayment: true, suppliersManage: true, costView: true, ...o.can },
});
const get = (kind: string, qs: string) => GET(new NextRequest(`https://app.example/api/purchases/export/${kind}?${qs}`), { params: Promise.resolve({ kind }) } as never);
const lines = (text: string) => text.replace(/^\uFEFF/, "").split("\r\n");
const body = async (res: Response) => new TextDecoder("utf-8", { ignoreBOM: true }).decode(await res.arrayBuffer());

const aging = (): ApAging => ({
  truncated: false,
  rows: [
    { supplier_id: SUP, code: "00123", name: "+مورد", currency: "SDG", balance: 9000, not_due: 4000, d0_30: 3000, d31_60: 1000, d61_90: 500, d90_plus: 500, overdue: 5000, due_7d: 2500, advance: 0 },
    { supplier_id: "s2", code: "S00002", name: "مورد مقدّم", currency: "USD", balance: 0, not_due: 0, d0_30: 0, d31_60: 0, d61_90: 0, d90_plus: 0, overdue: 0, due_7d: 0, advance: 120 },
    { supplier_id: "s3", code: "S00003", name: "صفر", currency: "SDG", balance: 0, not_due: 0, d0_30: 0, d31_60: 0, d61_90: 0, d90_plus: 0, overdue: 0, due_7d: 0, advance: 0 },
  ],
});
const statement = (scoped = false): SupplierStatement => ({
  supplier: { id: SUP, code: "S00001", name: "مورد", currency: "SDG" }, from: null, to: "2026-12-20", currency: "SDG", opening_balance: 0,
  rows: [
    { entry_id: "e1", number: "PI-1", entry_date: "2026-12-02", line_no: 1, source_type: "purchase_invoice", description: null, memo: null, debit: 0, credit: 1000, balance: 1000 },
    { entry_id: "e2", number: null, entry_date: "2026-12-09", line_no: 1, source_type: "voucher", description: null, memo: null, debit: 400.25, credit: 0, balance: 599.75 },
  ],
  totals: { debit: 400.25, credit: 1000 }, closing_balance: 599.75, truncated: false, branch_scoped: scoped,
});

const CAT = "99999999-0000-4000-8000-000000000002";
const supplierRow = (over: Partial<SupplierRow> = {}): SupplierRow & { bankAccountNo: string; iban: string } => ({
  id: SUP, code: "00007", name: "مورد الخرطوم", phone: "0911222333", address: "شارع", currency: "SDG", paymentTermsDays: 30, notes: null, isActive: true,
  taxNumber: "0300123", commercialRegistration: null, contactName: "علي", email: "a@example.com",
  supplierKind: "imported", country: "CN", categoryId: CAT, creditLimit: "250000",
  // the row must never carry bank data into the file even if some read one day put it there
  bankAccountNo: "9876543210", iban: "SD21 1234 5678 9012 34", ...over,
});

beforeEach(() => {
  vi.resetAllMocks();
  cats.categories.mockResolvedValue([{ id: CAT, kind: "supplier", nameAr: "خدمات", nameEn: "Services", isActive: true }]);
  svc.currentUserId.mockResolvedValue("u1");
  svc.shellData.mockResolvedValue(shell());
  svc.apAgingResult.mockResolvedValue(ok(aging()));
  svc.supplier.mockResolvedValue({ id: SUP, code: "S00001", name: "مورد" });
  svc.statement.mockResolvedValue(ok(statement()));
  svc.suppliersAll.mockResolvedValue({ rows: [supplierRow(), supplierRow({ id: "s2", code: "S2", name: "مورد +2", phone: null, taxNumber: null, isActive: false, currency: "USD", supplierKind: null, country: null, categoryId: null, creditLimit: null })], cut: false });
});

describe("GET /api/purchases/export/<kind>: who may download", () => {
  it("refuses a bad request, a signed-out caller and a non-member before any read", async () => {
    expect((await get("nope", `company=${C}`)).status).toBe(400);
    expect((await get("ap-aging", `company=x`)).status).toBe(400);
    svc.currentUserId.mockResolvedValueOnce(null);
    expect((await get("ap-aging", `company=${C}`)).status).toBe(401);
    svc.shellData.mockResolvedValueOnce(null);
    expect((await get("ap-aging", `company=${C}`)).status).toBe(403);
    expect(svc.apAgingResult).not.toHaveBeenCalled();
  });
  it("gives no file without inventory.cost.view (every purchase figure is cost), whatever the purchases right", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { costView: false } }));
    const aging403 = await get("ap-aging", `company=${C}`);
    expect(aging403.status).toBe(403);
    expect(aging403.headers.get("content-type")).toMatch(/json/);
    expect((await get("supplier-statement", `company=${C}&supplier=${SUP}`)).status).toBe(403);
    expect(svc.apAgingResult).not.toHaveBeenCalled();
    expect(svc.statement).not.toHaveBeenCalled();
  });
  it("gives no aging without purchases.payment.post or suppliers.manage, but a statement to any purchases right", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { purchasePayment: false, suppliersManage: false, purchaseInvoice: true } }));
    expect((await get("ap-aging", `company=${C}`)).status).toBe(403);
    expect((await get("supplier-statement", `company=${C}&supplier=${SUP}`)).status).toBe(200);
    svc.shellData.mockResolvedValue(shell({ can: { purchasePayment: false, suppliersManage: false } })); // no purchases right at all
    expect((await get("supplier-statement", `company=${C}&supplier=${SUP}`)).status).toBe(403);
  });
  it("passes on the RPC's refusal and its rate limit", async () => {
    svc.apAgingResult.mockResolvedValueOnce({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect((await get("ap-aging", `company=${C}`)).status).toBe(403);
    svc.apAgingResult.mockResolvedValueOnce({ ok: false, code: "RATE_LIMITED" });
    expect((await get("ap-aging", `company=${C}`)).status).toBe(429);
  });
});

describe("ap-aging", () => {
  it("lists what the page lists (something owed or an advance), each in his currency; the code keeps its zeros; a typed name is text", async () => {
    const res = await get("ap-aging", `company=${C}`);
    expect(res.headers.get("content-disposition")).toMatch(/^attachment; filename="purchases-ap-aging-\d{4}-\d{2}-\d{2}\.csv"$/);
    const text = await body(res);
    expect(text.charCodeAt(0)).toBe(0xfeff);
    const l = lines(text);
    expect(l[0]).toBe("الرمز,المورد,العملة,علينا,لم يستحق,متأخر حتى 30 يوماً,31–60 يوماً,61–90 يوماً,أكثر من 90 يوماً,متأخر,يستحق خلال 7 أيام,مقدّم له");
    expect(l[1]).toBe("=\"00123\",'+مورد,SDG,9000,4000,3000,1000,500,500,5000,2500,0");
    expect(l[2]).toBe("S00002,مورد مقدّم,USD,0,0,0,0,0,0,0,0,120");
    expect(l).toHaveLength(4); // header, the two suppliers the page lists, and the empty piece after the last CRLF
  });
  it("keeps the current branch, and only one of the member's own", async () => {
    await get("ap-aging", `company=${C}&branch=${B1}`);
    expect(svc.apAgingResult).toHaveBeenLastCalledWith(C, { branchIds: [B1] });
    svc.shellData.mockResolvedValue(shell({ branches: [B1] }));
    await get("ap-aging", `company=${C}&branch=${B2}`);
    expect(svc.apAgingResult).toHaveBeenLastCalledWith(C, { branchIds: undefined });
  });
  it("says so when the list was cut", async () => {
    svc.apAgingResult.mockResolvedValue(ok({ ...aging(), truncated: true }));
    expect(await body(await get("ap-aging", `company=${C}`))).toMatch(/القائمة طويلة/);
  });
});

describe("supplier-statement", () => {
  it("needs a supplier id and valid dates; answers not found for a supplier the member cannot read", async () => {
    expect((await get("supplier-statement", `company=${C}&supplier=x`)).status).toBe(400);
    expect((await get("supplier-statement", `company=${C}&supplier=${SUP}&to=soon`)).status).toBe(400);
    svc.supplier.mockResolvedValueOnce(null);
    expect((await get("supplier-statement", `company=${C}&supplier=${SUP}`)).status).toBe(404);
  });
  it("the ledger as the page: opening, the movements with their sides, closing; a branch-scoped statement says so", async () => {
    svc.statement.mockResolvedValue(ok(statement(true)));
    const res = await get("supplier-statement", `company=${C}&supplier=${SUP}&to=2026-12-20`);
    expect(svc.statement).toHaveBeenCalledWith(C, SUP, null, "2026-12-20");
    const l = lines(await body(res));
    expect(l[0]).toBe("التاريخ,البيان,له,سُدّد / أُرجع,الرصيد");
    expect(l[1]).toBe(",مورد (S00001) — رصيد أول المدة,,,0");
    expect(l[2]).toBe("2026-12-02,فاتورة مشتريات · PI-1,1000,,1000");
    expect(l[3]).toBe("2026-12-09,سداد,,400.25,599.75");
    expect(l[4]).toBe("2026-12-20,علينا له الآن,1000,400.25,599.75");
    expect(l[5]).toBe("يظهر هنا ما يخص فروعك فقط.");
  });
});

describe("suppliers (the list)", () => {
  it("the page's list; the code, the phone and the legal numbers keep their zeros; never bank data, never the contact's e-mail", async () => {
    const res = await get("suppliers", `company=${C}`);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-disposition")).toMatch(/filename="purchases-suppliers-\d{4}-\d{2}-\d{2}\.csv"/);
    const text = await body(res);
    const l = lines(text);
    expect(l[0]).toBe("الرمز,الاسم,الهاتف,الرقم الضريبي,السجل التجاري,العملة,الحالة,محلي أو مستورد,الدولة,التصنيف,حد الائتمان");
    expect(l[1]).toBe('="00007",مورد الخرطوم,="0911222333",="0300123",,SDG,نشط,مستورد,الصين,خدمات,250000');
    expect(l[2]).toBe("S2,مورد +2,,,,USD,موقوف,,,,");
    for (const gone of ["9876543210", "SD21", "bankAccountNo", "iban", "example.com", "شارع"]) expect(text).not.toContain(gone);
  });
  it("needs a purchases right but not the cost view (no figure of this list is cost), as the page", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { costView: false, purchasePayment: false, suppliersManage: false, purchaseInvoice: true } }));
    expect((await get("suppliers", `company=${C}`)).status).toBe(200);
    svc.shellData.mockResolvedValue(shell({ can: { costView: true, purchasePayment: false, suppliersManage: false } })); // no purchases right
    expect((await get("suppliers", `company=${C}`)).status).toBe(403);
  });
  it("keeps the search and the status; refuses a status that is not one; a cut list says to narrow the filter", async () => {
    await get("suppliers", `company=${C}&q=%D9%85%D9%88%D8%B1%D8%AF&status=inactive`);
    expect(svc.suppliersAll).toHaveBeenLastCalledWith(C, { q: "مورد", status: "inactive" });
    // T009: the kind, country and category reach both reads; anything that is none of them is no filter
    await get("suppliers", `company=${C}&kind=imported&country=CN&category=${CAT}`);
    expect(svc.suppliersAll).toHaveBeenLastCalledWith(C, { q: "", status: "active", kind: "imported", country: "CN", categoryId: CAT });
    await get("ap-aging", `company=${C}&kind=local&country=sudan&category=x`);
    expect(svc.apAgingResult).toHaveBeenLastCalledWith(C, { branchIds: undefined, kind: "local" });
    expect((await get("suppliers", `company=${C}&status=gone`)).status).toBe(400);
    svc.suppliersAll.mockResolvedValue({ rows: [supplierRow()], cut: true });
    const l = lines(await body(await get("suppliers", `company=${C}`))).filter((x) => x !== "");
    expect(l.at(-1)).toMatch(/^قُطع هذا الملف عند 10,?000 سطر\. ضيّق المرشّح/);
  });
});

describe("invoices (T009: the purchase invoices list)", () => {
  const row = { id: "i", number: "PUR-1", status: "posted", supplierId: SUP, supplierName: "=مورد", supplierInvoiceNo: "0077", supplierInvoiceDate: "2026-12-01", invoiceDate: "2026-12-15", dueDate: "2026-12-31", currency: "SDG", total: 50, balanceDue: 50,
    createdAt: "2026-12-15T09:00:00Z", supplierTermsDays: 30 };
  it("needs a right over purchase invoices and the cost view, as the page", async () => {
    for (const [can, status] of [[{ purchaseInvoice: true }, 200], [{ purchaseOrder: true }, 200], [{}, 403], [{ purchaseInvoice: true, costView: false }, 403]] as const) {
      svc.invoicesAll.mockResolvedValue({ rows: [row], cut: false });
      svc.shellData.mockResolvedValue(shell({ can }));
      expect((await get("invoices", `company=${C}`)).status).toBe(status);
    }
    expect(svc.invoicesAll).toHaveBeenCalledTimes(2);
  });
  it("the page's tab and branch; the supplier's date in its column; a cut list says so", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { purchaseInvoice: true } }));
    svc.invoicesAll.mockResolvedValue({ rows: [row], cut: true });
    const l = lines(await body(await get("invoices", `company=${C}&tab=drafts&branch=${B1}`)));
    expect(svc.invoicesAll).toHaveBeenLastCalledWith(C, { branchId: B1, status: "draft" });
    expect(l[1]).toMatch(/^PUR-1,2026-12-15,2026-12-01,2026-12-31,'=مورد,="0077",SDG,50,/);
    expect(l[2]).toMatch(/^قُطع هذا الملف عند 5,?000/);
  });
});
