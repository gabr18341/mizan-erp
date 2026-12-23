import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";
import { createTranslator } from "next-intl";
import ar from "@/i18n/ar.json";
import type { ItemListRow } from "@/types/inventory";

// The Excel (CSV) export of the items list: the page's filters and branch, through the same itemsPage call; average and last cost only for a
// member holding inventory.cost.view; codes keep their zeros; a typed name never runs as a formula; a file that hits the cap says so.
const svc = vi.hoisted(() => ({ currentUserId: vi.fn(), listCategories: vi.fn(), listUnits: vi.fn(), listPriceLists: vi.fn(), listSupplierOptions: vi.fn(), itemsPage: vi.fn(), shellData: vi.fn() }));
vi.mock("@/features/inventory/service", () => ({ inventoryService: svc }));
vi.mock("@/features/platform/service", () => ({ platformService: { shellData: svc.shellData } }));
vi.mock("next-intl/server", () => ({
  getLocale: async () => "ar",
  getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }),
}));

import { GET } from "../route";

const C = "cccccccc-0000-4000-8000-000000000001";
const B1 = "11111111-1111-4111-8111-111111111111";
const B2 = "22222222-2222-4222-8222-222222222222";
const CAT = "aaaaaaaa-0000-4000-8000-000000000001";
const UNIT = "bbbbbbbb-0000-4000-8000-000000000001";
const LIST = "dddddddd-0000-4000-8000-000000000001";
const shell = (o: { branches?: string[]; can?: Record<string, boolean> } = {}) => ({
  company: { id: C, name: "بقالة الأمل" }, allBranches: !o.branches,
  branches: (o.branches ?? [B1, B2]).map((id) => ({ id, nameAr: id, nameEn: null, isActive: true })),
  can: { inventory: true, costView: true, ...o.can },
});
const get = (qs: string) => GET(new NextRequest(`https://app.example/api/inventory/items/export?${qs}`));
const lines = (text: string) => text.replace(/^\uFEFF/, "").split("\r\n");
const body = async (res: Response) => new TextDecoder("utf-8", { ignoreBOM: true }).decode(await res.arrayBuffer());

const row = (over: Partial<ItemListRow> = {}): ItemListRow => ({
  id: "i1", code: "00123", nameAr: "سكر", nameEn: "Sugar", kind: "stock", categoryId: CAT, baseUnitId: UNIT, priceCurrency: "SDG", trackBatches: false, isWeighed: false,
  isActive: true, minStock: null, basePrice: "5000", onHand: "12.5", ...over,
});
const withCost = (r: ItemListRow): ItemListRow => ({ ...r, cost: { avg: "3000", last: "3200" } });

beforeEach(() => {
  vi.resetAllMocks();
  svc.currentUserId.mockResolvedValue("u1");
  svc.shellData.mockResolvedValue(shell());
  svc.listCategories.mockResolvedValue([{ id: CAT, parentId: null, nameAr: "مواد غذائية", nameEn: "Food", isActive: true }]);
  svc.listUnits.mockResolvedValue([{ id: UNIT, nameAr: "كيلو", nameEn: "Kg", isActive: true, allowsFractions: true }]);
  svc.listSupplierOptions.mockResolvedValue([{ id: "s1", code: "S1", name: "مورد", isActive: true }]);
  svc.listPriceLists.mockResolvedValue([{ id: LIST, isDefault: true }, { id: "other", isDefault: false }]);
  svc.itemsPage.mockImplementation(async (_c: string, _f: unknown, _a: unknown, o: { costVisible: boolean }) => ({
    rows: [o.costVisible ? withCost(row()) : row()], next: null, costVisible: o.costVisible,
  }));
});

describe("GET /api/inventory/items/export: who may download", () => {
  it("refuses a bad request, a signed-out caller, a non-member and a member without inventory, before any read", async () => {
    expect((await get("company=x")).status).toBe(400);
    svc.currentUserId.mockResolvedValueOnce(null);
    expect((await get(`company=${C}`)).status).toBe(401);
    svc.shellData.mockResolvedValueOnce(null);
    expect((await get(`company=${C}`)).status).toBe(403);
    svc.shellData.mockResolvedValueOnce(shell({ can: { inventory: false } }));
    const refused = await get(`company=${C}`);
    expect(refused.status).toBe(403);
    expect(refused.headers.get("content-type")).toMatch(/json/);
    expect(svc.itemsPage).not.toHaveBeenCalled();
  });
  it("refuses a filter that is not one, naming it", async () => {
    for (const [qs, field] of [["category=nope", "category"], ["kind=gold", "kind"], ["status=deleted", "status"]] as const) {
      const res = await get(`company=${C}&${qs}`);
      expect(res.status).toBe(400);
      expect(await res.json()).toMatchObject({ detail: { errors: [{ field, code: "invalid" }] } });
    }
    const unknown = await get(`company=${C}&category=${B1}`); // a category the page would not offer
    expect(unknown.status).toBe(400);
    expect(svc.itemsPage).not.toHaveBeenCalled();
  });
});

describe("cost", () => {
  it("a member without inventory.cost.view gets no cost column and no cost number, and the page is read without cost", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { costView: false } }));
    // even a read that wrongly carried cost does not put it in the file
    svc.itemsPage.mockResolvedValue({ rows: [withCost(row())], next: null, costVisible: true });
    const text = await body(await get(`company=${C}`));
    expect(svc.itemsPage).toHaveBeenCalledWith(C, expect.anything(), null, expect.objectContaining({ costVisible: false }));
    expect(lines(text)[0]).toBe("الرمز,الاسم,التصنيف,الوحدة,سعر القطاعي,العملة,الرصيد,الحالة");
    expect(text).not.toMatch(/التكلفة|متوسط|3000|3200/);
  });
  it("a member with it gets the average and the last cost", async () => {
    const l = lines(await body(await get(`company=${C}`)));
    expect(l[0]).toBe("الرمز,الاسم,التصنيف,الوحدة,سعر القطاعي,العملة,الرصيد,متوسط التكلفة,آخر تكلفة,الحالة");
    expect(l[1]).toBe('="00123",سكر,مواد غذائية,كيلو,5000,SDG,12.5,3000,3200,نشط');
  });
});

describe("the file", () => {
  it("BOM, CRLF, an ASCII file name; a typed name is text, a negative stock stays a number, a service has no stock, no price = empty", async () => {
    svc.itemsPage.mockResolvedValue({ rows: [
      row({ nameAr: "=HYPERLINK(\"x\")", onHand: "-3" }),
      row({ id: "i2", code: "SV1", kind: "service", onHand: null, basePrice: null, categoryId: null, isActive: false }),
    ], next: null, costVisible: false });
    svc.shellData.mockResolvedValue(shell({ can: { costView: false } }));
    const res = await get(`company=${C}`);
    expect(res.headers.get("content-disposition")).toMatch(/^attachment; filename="inventory-items-\d{4}-\d{2}-\d{2}\.csv"$/);
    expect(res.headers.get("cache-control")).toBe("private, no-store");
    const text = await body(res);
    expect(text.charCodeAt(0)).toBe(0xfeff);
    const l = lines(text);
    expect(l[1]).toBe('="00123","\'=HYPERLINK(""x"")",مواد غذائية,كيلو,5000,SDG,-3,نشط');
    expect(l[2]).toBe("SV1,سكر,,كيلو,,,,موقوف");
  });
  it("keeps the page's filters and branch: the category, kind, status and brand, and a branch of the member's own", async () => {
    await get(`company=${C}&category=${CAT}&kind=stock&status=all&brand=Kenar&branch=${B2}`);
    expect(svc.itemsPage).toHaveBeenLastCalledWith(C, { categoryId: CAT, kind: "stock", status: "all", brand: "Kenar" }, null,
      { costVisible: true, defaultListId: LIST, branchId: B2, pageSize: 500, more: true });
    svc.shellData.mockResolvedValue(shell({ branches: [B1] }));
    await get(`company=${C}&branch=${B2}`); // not his: ignored, the read is scoped by RLS
    expect(svc.itemsPage).toHaveBeenLastCalledWith(C, { categoryId: undefined, kind: undefined, status: "active" }, null, expect.objectContaining({ branchId: null }));
  });
});

describe("a large list", () => {
  const page = (n: number, next: boolean) => ({
    rows: Array.from({ length: 500 }, (_, i) => row({ id: `i${n}-${i}`, code: `${n * 500 + i}`, onHand: "1" })),
    next: next ? { name: `n${n}`, id: `i${n}` } : null, costVisible: false,
  });
  it("follows every page by its cursor, in pages of 500", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { costView: false } }));
    svc.itemsPage.mockResolvedValueOnce(page(0, true)).mockResolvedValueOnce(page(1, true)).mockResolvedValueOnce(page(2, false));
    const l = lines(await body(await get(`company=${C}`)));
    expect(svc.itemsPage).toHaveBeenCalledTimes(3);
    expect(svc.itemsPage.mock.calls[1][2]).toEqual({ name: "n0", id: "i0" });
    expect(svc.itemsPage.mock.calls[2][2]).toEqual({ name: "n1", id: "i1" });
    expect(l).toHaveLength(1 + 1500 + 1); // header, 1500 rows, the empty piece after the last CRLF
    expect(l.join("\n")).not.toMatch(/قُطع/);
  });
  it("at 20,000 rows it stops and says so on the last line: never a silently cut file", async () => {
    svc.shellData.mockResolvedValue(shell({ can: { costView: false } }));
    svc.itemsPage.mockImplementation(async () => page(1, true));
    const l = lines(await body(await get(`company=${C}`))).filter((x) => x !== "");
    expect(svc.itemsPage).toHaveBeenCalledTimes(40);
    expect(l).toHaveLength(1 + 20_000 + 1);
    expect(l.at(-1)).toMatch(/^قُطع هذا الملف عند 20,?000 سطر\. ضيّق المرشّح/);
  });
});
