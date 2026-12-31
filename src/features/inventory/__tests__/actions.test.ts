import { beforeEach, describe, expect, it, vi } from "vitest";

const svc = vi.hoisted(() => ({
  currentUserId: vi.fn<() => Promise<string | null>>(),
  saveItem: vi.fn(), bulkPrice: vi.fn(), validateImport: vi.fn(), applyImport: vi.fn(), generateBarcode: vi.fn(), setBranchPrice: vi.fn(),
  saveCategory: vi.fn(), saveUnit: vi.fn(), savePriceList: vi.fn(),
}));
const stock = vi.hoisted(() => ({ postReceipt: vi.fn() }));
vi.mock("../service", () => ({ inventoryService: svc, stockService: stock }));

import { bulkPriceAction, importItemsAction, postReceiptAction, saveItemAction, validateImportAction } from "../actions";

const C = "11111111-1111-4111-8111-111111111111";
const U = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const base = { companyId: C, code: "A", nameAr: "س", kind: "stock", baseUnitId: U, priceCurrency: "SDG", trackBatches: false, isWeighed: false,
  units: [{ unitId: U, factor: "1", barcodes: [] }] } as Parameters<typeof saveItemAction>[0];

beforeEach(() => vi.resetAllMocks());

describe("inventory actions", () => {
  it("validate before session: a bad factor never reaches the service", async () => {
    const res = await saveItemAction({ ...base, units: [{ unitId: U, factor: "abc", barcodes: [] }] });
    expect(res).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(svc.currentUserId).not.toHaveBeenCalled();
  });
  it("no session is NOT_AUTHENTICATED", async () => {
    svc.currentUserId.mockResolvedValue(null);
    expect(await saveItemAction({ ...base })).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(svc.saveItem).not.toHaveBeenCalled();
  });
  it("a valid item reaches the service with decimals normalised (٢٤ -> 24)", async () => {
    svc.currentUserId.mockResolvedValue("u");
    svc.saveItem.mockResolvedValue({ ok: true, data: { id: "i" }, warnings: [] });
    await saveItemAction({ ...base, units: [{ unitId: U, factor: "1", barcodes: [" 111 "] }, { unitId: U, factor: "٢٤", barcodes: [] }] });
    expect(svc.saveItem.mock.calls[0][0].units).toEqual([{ unitId: U, factor: "1", barcodes: ["111"] }, { unitId: U, factor: "24", barcodes: [] }]);
  });
  it("bulk update takes the percent as typed text and refuses what the RPC would (outside -90..500)", async () => {
    expect(await bulkPriceAction({ companyId: C, priceListId: U, percent: "501" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(await bulkPriceAction({ companyId: C, priceListId: U, percent: "5", requestId: "not-a-uuid" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    svc.currentUserId.mockResolvedValue("u");
    svc.bulkPrice.mockResolvedValue({ ok: true, data: { updated: 2 }, warnings: [] });
    await bulkPriceAction({ companyId: C, priceListId: U, percent: "−٥".replace("−", "-") });
    expect(svc.bulkPrice.mock.calls[0][0]).toMatchObject({ percent: "-5" });
  });
  it("import: validate takes rows; apply needs a request id; more than 2000 rows is refused before the session", async () => {
    const rows = [{ code: "A", name_ar: "س", base_unit: "حبة" }];
    expect(await importItemsAction({ companyId: C, rows } as never)).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    const many = Array.from({ length: 2001 }, () => rows[0]);
    expect(await validateImportAction({ companyId: C, rows: many })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(svc.currentUserId).not.toHaveBeenCalled();
    svc.currentUserId.mockResolvedValue("u");
    svc.applyImport.mockResolvedValue({ ok: true, data: { id: "j" }, warnings: [] });
    await importItemsAction({ companyId: C, rows, requestId: "6f1c9c3e-1111-4111-8111-111111111111", fileName: "a.csv" });
    expect(svc.applyImport).toHaveBeenCalled();
  });
});

describe("a receipt note is recorded in the name of the person whose screen it was written on", () => {
  const note = { companyId: C, requestId: U, invoiceId: U, warehouseId: U, lines: [{ invoiceLineId: U, unitId: U, qty: "4" }] };
  it("another person signed in meanwhile: refused before anything is sent", async () => {
    svc.currentUserId.mockResolvedValue(C);
    expect(await postReceiptAction({ ...note, by: U })).toEqual({ ok: false, code: "NOT_AUTHENTICATED", detail: { reason: "other_user" } });
    expect(stock.postReceipt).not.toHaveBeenCalled();
  });
  it("the same person, or a page that does not say who", async () => {
    svc.currentUserId.mockResolvedValue(U);
    stock.postReceipt.mockResolvedValue({ ok: true, data: { id: U }, warnings: [] });
    for (const x of [{ by: U }, {}]) expect(await postReceiptAction({ ...note, ...x })).toMatchObject({ ok: true });
  });
});
