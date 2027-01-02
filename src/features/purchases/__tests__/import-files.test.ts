import { NextRequest } from "next/server";
import { createTranslator } from "next-intl";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { ok } from "@/lib/actions/result";
import type { ImportCosts, ImportExpensesReport } from "@/types/import-costs";

// The two files of T013 PR 5b: the cost sheet of a shipment (a column a kind, its foot as rows, and the word that it is internal) and the import expenses. Who gets them, and what stands in them.
const svc = vi.hoisted(() => ({ currentUserId: vi.fn(), importCosts: vi.fn(), importExpensesAll: vi.fn(), shellData: vi.fn() }));
vi.mock("@/features/purchases/service", () => ({ purchasesService: svc }));
vi.mock("@/features/parties/service", () => ({ partiesService: {} }));
vi.mock("@/features/platform/service", () => ({ platformService: { shellData: svc.shellData } }));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
import { GET } from "@/app/api/purchases/export/[kind]/route";

const C = "cccccccc-0000-4000-8000-000000000001", B1 = "11111111-1111-4111-8111-111111111111", B2 = "22222222-2222-4222-8222-222222222222", INV = "eeeeeeee-0000-4000-8000-000000000001";
const may = (can: Record<string, boolean>) => svc.shellData.mockResolvedValue({ company: { id: C, name: "بقالة الأمل" }, allBranches: true, branches: [B1, B2].map((id) => ({ id, nameAr: id, nameEn: null, isActive: true })), can });
const get = (kind: string, qs: string) => GET(new NextRequest(`https://app.example/api/purchases/export/${kind}?company=${C}&${qs}`), { params: Promise.resolve({ kind }) } as never);
const lines = async (res: Response) => new TextDecoder().decode(await res.arrayBuffer()).split("\r\n").filter((l, i, a) => i < a.length - 1);
const name = (code: string, nameAr: string) => ({ code, nameAr, nameEn: null });
const item = (o: object) => ({ id: "l", lineNo: 1, itemId: "i", code: "FRA", nameAr: "صنف أ", nameEn: null, unit: "قطعة", ordered: 100, received: 95, short: 5, open: 0, returned: 0, kept: 95, goods: 2500000, extra: 0, shares: [], fromLost: 0, claimed: 0, credit: 0, left: 0, total: 0, onTheWay: 0, unitCost: null, ...o });
const costs = (): ImportCosts => ({
  invoice: { id: INV, number: "PUR-1", date: "2026-12-27", currency: "USD", exchangeRate: 2500, total: 3000, isImport: true, incoterm: "CIF", branchId: B1, supplier: { id: "s", name: "=مورد" }, receiptStatus: "done" },
  kinds: [{ accountId: "k1", name: name("5121", "جمارك"), amount: 900000, pct: 12 }, { accountId: null, name: null, amount: 612000, pct: 8.16 }],
  lines: [item({ shares: [{ accountId: "k1", amount: 300000 }, { accountId: null, amount: 612000 }], claimed: -125000, total: 3287000, unitCost: 34600.0001 }), item({ id: "m", code: "FRB", nameAr: "=صنف", goods: 5000000, kept: 48, shares: [{ accountId: "k1", amount: 600000 }], total: 5600000, unitCost: 116666.6667 })],
  sums: { goods: 7500000, extra: 0, distributed: 1512000, all: 9012000, kept: 8887000, onTheWay: 0, claimsOpen: 0, claimsAccepted: 0, claimsRefused: 125000, lost: 125000, credit: 0, returned: 0, cents: 0 },
});
const report = (): ImportExpensesReport & { cut: boolean } => ({
  cut: false, totals: { count: 2, amount: 1530070, distributed: 1000070, remaining: 530000 },
  groups: [{ key: INV, name: "PUR-1", count: 1, amount: 1000000, distributed: 1000000, remaining: 0 }, { key: "hidden", name: null, count: 1, amount: 70, distributed: 70, remaining: 0 }, { key: "none", name: null, count: 1, amount: 530000, distributed: 0, remaining: 530000 }],
  rows: [{ journalLineId: "j1", entryId: "e1", number: "JV-9", documentNumber: "IEX-1", sourceType: "purchase_expense", sourceId: "x", date: "2026-12-28", kind: name("5122", "شحن دولي"), supplier: { id: "s", name: "+شركة" }, currency: "USD", amountCurrency: 600, amount: 1530000, distributed: 1000000, remaining: 530000,
    invoices: [{ id: INV, number: "PUR-1", amount: 1000000 }] },
  { journalLineId: "j2", entryId: "e2", number: "JV-10", documentNumber: null, sourceType: "manual", sourceId: "e2", date: "2026-12-28", kind: name("5121", "جمارك"), supplier: null, currency: "SDG", amountCurrency: 70, amount: 70, distributed: 70, remaining: 0, invoices: [{ id: null, number: null, amount: 70 }] }],
});
beforeEach(() => { vi.resetAllMocks(); svc.currentUserId.mockResolvedValue("me"); may({ costView: true, purchaseInvoice: true, periods: true }); svc.importCosts.mockResolvedValue(ok(costs())); svc.importExpensesAll.mockResolvedValue(ok(report())); });

describe("the file of the cost sheet", () => {
  it("a column a kind, each line adding up to its cost, then where it went, and that it is internal; no amount and no number in its name", async () => {
    const res = await get("import-costs", `invoice=${INV}`), l = await lines(res);
    expect(res.headers.get("content-disposition")).toMatch(/filename="import-costs-\d{4}-\d{2}-\d{2}\.csv"/); expect(res.headers.get("cache-control")).toContain("no-store");
    expect(l[0].replace(/^\uFEFF/, "")).toBe("الصنف,الكمية,الوحدة,تكلفة الشراء,جمارك,مصروف من فرع آخر,خرج بمطالبة,التكلفة,تكلفة الوحدة");
    expect(l[1]).toBe("صنف أ (FRA),95,قطعة,2500000,300000,612000,-125000,3287000,34600.0001");
    expect(l[2]).toBe("'=صنف (FRB),48,قطعة,5000000,600000,0,0,5600000,116666.6667");   // a typed name is never a formula
    const foot = l.slice(3).map((x) => x.replace(/,+$/, ""));
    expect(foot).toEqual(["", "أين ذهبت", "تكلفة ما بقي لنا,8887000", "خسارة,125000", "منها ما رفضه المورد,125000", "تكلفة الشحنة كلها,9012000", "", "ورقة داخلية: فيها تكلفة البضاعة"]);
  });
  it("as its page: the cost view and a right that reads purchases; what is not there is 404", async () => {
    for (const can of [{ purchaseInvoice: true }, { costView: true, purchasePayment: true }, { costView: true, periods: true }, { inventory: true }] as Record<string, boolean>[]) { may(can); expect((await get("import-costs", `invoice=${INV}`)).status).toBe(403); }
    expect(svc.importCosts).not.toHaveBeenCalled();
    may({ costView: true, purchaseOrder: true }); expect((await get("import-costs", `invoice=${INV}`)).status).toBe(200);
    svc.importCosts.mockResolvedValue({ ok: false, code: "NOT_FOUND" }); expect((await get("import-costs", `invoice=${INV}`)).status).toBe(404);
    expect((await get("import-costs", "invoice=x")).status).toBe(400);
  });
});

describe("the file of the import expenses", () => {
  it("the groups, then the expenses under their own headings; the branch and the filters of the page", async () => {
    const l = await lines(await get("import-expenses", `from=2026-12-01&to=2026-12-31&state=open&by=invoice&branch=${B2}`));
    expect(svc.importExpensesAll).toHaveBeenCalledWith(C, { from: "2026-12-01", to: "2026-12-31", branchIds: [B2], state: "open", groupBy: "invoice" });
    expect(l.map((x) => x.replace(/^\uFEFF/, ""))).toEqual(["الشحنة,المصاريف,الموزَّع,المتبقي", "PUR-1,1000000,1000000,0", "شحنة في فرع لا تراه,70,70,0", "لم يُوزَّع بعد,530000,0,530000", "الإجمالي,1530070,1000070,530000", "",
      "الرقم,القيد,التاريخ,النوع,المورد,العملة,المبلغ بعملته,المبلغ,الموزَّع,المتبقي,شحناتها", "IEX-1,JV-9,2026-12-28,شحن دولي,'+شركة,USD,600,1530000,1000000,530000,PUR-1: 1000000", ",JV-10,2026-12-28,جمارك,,SDG,70,70,70,0,شحنة في فرع لا تراه: 70", "", "ورقة داخلية: فيها تكلفة البضاعة"]);
  });
  it("as its tab: who closes periods and sees costs gets it without a right of purchases, and no other file", async () => {
    may({ costView: true, periods: true }); expect((await get("import-expenses", "")).status).toBe(200);
    for (const k of ["ap-aging", "invoices", "suppliers", `import-costs`]) expect((await get(k, `invoice=${INV}`)).status).toBe(403);
    for (const can of [{ purchaseInvoice: true, periods: true }, { costView: true, suppliersManage: true }, { periods: true }] as Record<string, boolean>[]) { may(can); expect((await get("import-expenses", "")).status).toBe(403); }
  });
  it("says when it was cut; refuses an unknown filter", async () => {
    svc.importExpensesAll.mockResolvedValue(ok({ ...report(), cut: true })); expect((await lines(await get("import-expenses", ""))).at(-1)).toContain("5000");
    for (const q of ["state=half", "by=day", "from=31/12/2026"]) expect((await get("import-expenses", q)).status).toBe(400);
  });
});
