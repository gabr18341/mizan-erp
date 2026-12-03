import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";
import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import { sampleReport } from "@/app/design/inventory-reports-sample";
import { toView } from "@/lib/inventory/reports";
import type { InventoryReport, ReportQuery } from "@/lib/inventory/reports";

// The Excel (CSV) export route of the inventory report pages: the same permission and filter checks as the page, cost columns only
// for a member holding inventory.cost.view, formula-safe cells, a UTF-8 BOM and an ASCII file name.
const svc = vi.hoisted(() => ({
  currentUserId: vi.fn(), listCategories: vi.fn(), csv: vi.fn(), warehousesWithInactive: vi.fn(), shellData: vi.fn(),
}));
vi.mock("@/features/inventory/service", () => ({
  inventoryService: { currentUserId: svc.currentUserId, listCategories: svc.listCategories },
  reportService: { csv: svc.csv },
  stockService: { warehousesWithInactive: svc.warehousesWithInactive },
}));
vi.mock("@/features/platform/service", () => ({ platformService: { shellData: svc.shellData } }));
vi.mock("next-intl/server", () => ({
  getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }),
}));

import { GET } from "../route";

const C = "cccccccc-0000-4000-8000-000000000001";
const B1 = "11111111-1111-4111-8111-111111111111";
const B2 = "22222222-2222-4222-8222-222222222222";
const W1 = "bbbbbbbb-0000-4000-8000-000000000001";
const W2 = "bbbbbbbb-0000-4000-8000-000000000003";
const shell = (o: { costView?: boolean; inventory?: boolean; allBranches?: boolean } = {}) => ({
  company: { id: C, name: "بقالة الأمل" }, allBranches: o.allBranches ?? true,
  branches: [{ id: B1, nameAr: "الفرع الرئيسي", nameEn: null, isActive: true }, { id: B2, nameAr: "فرع الخرطوم", nameEn: null, isActive: true }],
  can: { inventory: o.inventory ?? true, costView: o.costView ?? true },
});
const get = (report: string, qs: string) => GET(new NextRequest(`https://app.example/api/inventory/reports/${report}?${qs}`), { params: Promise.resolve({ report }) } as never);
const body = async (res: Response) => new TextDecoder("utf-8", { ignoreBOM: true }).decode(await res.arrayBuffer());

beforeEach(() => {
  vi.resetAllMocks();
  svc.currentUserId.mockResolvedValue("u1");
  svc.shellData.mockResolvedValue(shell());
  svc.warehousesWithInactive.mockResolvedValue([
    { id: W1, code: "MAIN", nameAr: "المخزن الرئيسي", nameEn: null, branchId: B1 },
    { id: W2, code: "KH", nameAr: "مخزن الخرطوم", nameEn: null, branchId: B2 },
  ]);
  svc.listCategories.mockResolvedValue([]);
  // as the service: the view keeps cost only for a member holding inventory.cost.view, even when the answer carried cost keys
  svc.csv.mockImplementation(async (kind: InventoryReport, _c: string, _q: ReportQuery, o: { costView: boolean }) => {
    if (kind === "valuation" && !o.costView) return { status: "restricted" };
    const view = toView(kind, sampleReport(kind, { cost: true }), o.costView);
    return { status: "ok", view, item: null, capped: false };
  });
});

describe("GET /api/inventory/reports/<report>: who may download", () => {
  it("refuses a bad request, a signed-out caller and a non-member, each with its own status", async () => {
    expect((await get("nope", `company=${C}&format=csv`)).status).toBe(400);
    expect((await get("balances", `company=x&format=csv`)).status).toBe(400);
    expect((await get("balances", `company=${C}`)).status).toBe(400);
    svc.currentUserId.mockResolvedValueOnce(null);
    expect((await get("balances", `company=${C}&format=csv`)).status).toBe(401);
    svc.shellData.mockResolvedValueOnce(null);
    expect((await get("balances", `company=${C}&format=csv`)).status).toBe(403);
    svc.shellData.mockResolvedValueOnce(shell({ inventory: false }));
    expect((await get("balances", `company=${C}&format=csv`)).status).toBe(403);
    expect(svc.csv).not.toHaveBeenCalled();
  });
  it("the valuation is refused (403 cost_restricted) to a member without inventory.cost.view", async () => {
    svc.shellData.mockResolvedValue(shell({ costView: false }));
    const res = await get("valuation", `company=${C}&format=csv`);
    expect(res.status).toBe(403);
    expect(await res.json()).toMatchObject({ code: "INSUFFICIENT_PERMISSION", detail: { code: "cost_restricted" } });
    expect(res.headers.get("cache-control")).toBe("private, no-store");
  });
});

describe("the file", () => {
  it("UTF-8 with a BOM, CRLF rows, an ASCII file name with the company's day, private", async () => {
    const res = await get("balances", `company=${C}&format=csv`);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("text/csv; charset=utf-8");
    expect(res.headers.get("content-disposition")).toMatch(/^attachment; filename="inventory-balances-\d{4}-\d{2}-\d{2}\.csv"$/);
    expect(res.headers.get("cache-control")).toBe("private, no-store");
    const text = await body(res);
    expect(text.charCodeAt(0)).toBe(0xfeff);
    expect(text).toContain("\r\n");
    expect(text).toContain("SUG1");
  });
  it("a mixed report (write-offs) has its value columns for a cost member and none for another, whatever the answer carried", async () => {
    const withCost = await body(await get("write-offs", `company=${C}&format=csv`));
    svc.shellData.mockResolvedValue(shell({ costView: false }));
    const without = await body(await get("write-offs", `company=${C}&format=csv`));
    const head = (t: string) => t.slice(1).split("\r\n")[0];
    expect(head(withCost)).toContain("القيمة");
    expect(head(without)).not.toContain("القيمة");
    expect(without).not.toMatch(/39750|39,750/);
    expect(svc.csv.mock.calls.at(-1)?.[3]).toMatchObject({ costView: false });
  });
  it("a cell that a spreadsheet would run as a formula is written as text", async () => {
    svc.csv.mockImplementation(async (kind: InventoryReport, _c: string, _q: ReportQuery, o: { costView: boolean }) => {
      const raw = sampleReport(kind, { cost: true }) as { rows: Record<string, unknown>[] };
      raw.rows[0].name_ar = "=HYPERLINK(\"http://x\")";
      return { status: "ok", view: toView(kind, raw, o.costView), item: null, capped: false };
    });
    const text = await body(await get("balances", `company=${C}&format=csv`));
    expect(text).toContain(`"'=HYPERLINK(""http://x"")"`);
    expect(text).not.toMatch(/(^|,)=HYPERLINK/m);
  });
});

describe("the filters, checked as on the page (I2)", () => {
  it("a malformed value is a 400 naming the field; nothing is read", async () => {
    const res = await get("balances", `company=${C}&format=csv&warehouse=nope`);
    expect(res.status).toBe(400);
    expect(await res.json()).toMatchObject({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "warehouse", code: "invalid" }] } });
    expect(svc.csv).not.toHaveBeenCalled();
  });
  it("a warehouse that is not in the current branch's list is a 400 (not_in_list) and is never sent to the RPC", async () => {
    const res = await get("balances", `company=${C}&format=csv&branch=${B2}&warehouse=${W1}`);
    expect(res.status).toBe(400);
    expect(await res.json()).toMatchObject({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "warehouse", code: "not_in_list" }] } });
    expect(svc.csv).not.toHaveBeenCalled();
    // in its own branch it is read
    expect((await get("balances", `company=${C}&format=csv&branch=${B1}&warehouse=${W1}`)).status).toBe(200);
    expect(svc.csv.mock.calls[0][2]).toMatchObject({ warehouseId: W1 });
  });
  it("a category that is not in the company's list is a 400 (not_in_list)", async () => {
    svc.listCategories.mockResolvedValue([{ id: W2, nameAr: "مواد", nameEn: null }]);
    const res = await get("balances", `company=${C}&format=csv&category=${W1}`);
    expect(await res.json()).toMatchObject({ detail: { errors: [{ field: "category", code: "not_in_list" }] } });
    expect(svc.csv).not.toHaveBeenCalled();
  });
});
