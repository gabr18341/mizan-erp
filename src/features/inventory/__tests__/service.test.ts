import { describe, expect, it, vi } from "vitest";
import { makeInventoryService } from "../service";
import type { InventoryRepo } from "../repository";

const C = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const L = "33333333-3333-4333-8333-333333333333";
const U1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const U2 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2";

const ok = <T,>(data: T, warnings: { code: string }[] = []) => ({ ok: true as const, data, warnings });

/** A fake listItems that, like the real one, runs `alongside` with the page's id and kind and returns its answer as `extra`. */
function listed(rows: Record<string, unknown>[]) {
  return vi.fn(async (_c: string, o: { alongside?: (p: { id: string; kind: string }[]) => Promise<unknown> }) => ({
    rows, next: null, ...(o?.alongside ? { extra: await o.alongside(rows.map((r) => ({ id: r.id as string, kind: (r.kind as string) ?? "stock" }))) } : {}),
  }));
}

function repoWith(over: Partial<Record<keyof InventoryRepo, unknown>> = {}) {
  const repo = {
    currentUserId: vi.fn(async () => "u"),
    listCategories: vi.fn(async () => [
      { id: "food", parentId: null, nameAr: "غذاء", nameEn: null, isActive: true },
      { id: "juice", parentId: "food", nameAr: "عصائر", nameEn: null, isActive: true },
    ]),
    listItems: listed([{ id: "i1", code: "A", nameAr: "أ", basePrice: null }]),
    itemCosts: vi.fn(async () => new Map([["i1", { avg: "10", last: "9" }]])),
    onHand: vi.fn(async () => new Map<string, string>()),
    reserved: vi.fn(async () => new Map<string, Map<string, string>>()),
    warehouseScope: vi.fn(async () => ({ branchId: null, warehouses: new Map() })),
    itemLookup: vi.fn(async () => ok({ items: [], warnings: [] })),
    scaleBarcodeParse: vi.fn(async () => ok(null)),
    itemByScaleCode: vi.fn(async () => null),
    firstBranchId: vi.fn(async () => B),
    itemUpsert: vi.fn(async () => ok({ id: "x" })),
    itemPricesBulkUpdate: vi.fn(async () => ok({ updated: 3 })),
    importItemsValidate: vi.fn(async () => ok({ valid: true, errors: [] })),
    importItemsApply: vi.fn(async () => ok({ id: "j" })),
    countPricesInScope: vi.fn(async () => 7),
    ...over,
  };
  return repo as unknown as InventoryRepo & typeof repo;
}

describe("items page and cost confidentiality", () => {
  it("never reads cost for a member without inventory.cost.view", async () => {
    const repo = repoWith();
    const page = await makeInventoryService(repo).itemsPage(C, {}, null, { costVisible: false });
    expect(repo.itemCosts).not.toHaveBeenCalled();
    expect(page.costVisible).toBe(false);
    expect(page.rows[0]).not.toHaveProperty("cost");
  });

  it("adds cost for a member who may see it; a missing cost row is null", async () => {
    const repo = repoWith({ listItems: listed([{ id: "i1" }, { id: "i2" }]) });
    const page = await makeInventoryService(repo).itemsPage(C, {}, null, { costVisible: true });
    expect(page.costVisible).toBe(true);
    expect(page.rows.map((r) => r.cost)).toEqual([{ avg: "10", last: "9" }, null]);
  });

  it("a category filter includes its sub-categories", async () => {
    const repo = repoWith();
    await makeInventoryService(repo).itemsPage(C, { categoryId: "food" }, null, { costVisible: false });
    const arg = vi.mocked(repo.listItems).mock.calls[0] as unknown as [string, { categoryIds?: string[] }];
    expect((arg[1].categoryIds ?? []).sort()).toEqual(["food", "juice"]);
  });
});

describe("lookup", () => {
  const item = (id: string, match: string) => ({ id, code: "X", name_ar: "س", match, units: [], is_weighed: false, scale_code: null });

  it("a plain query goes to item_lookup with the caller's first branch", async () => {
    const repo = repoWith({ itemLookup: vi.fn(async () => ok({ items: [item("i1", "barcode")] }, [{ code: "RATE_STALE" }])) });
    const res = await makeInventoryService(repo).lookup(C, "6221234567893", {});
    expect(repo.itemLookup).toHaveBeenCalledWith(C, "6221234567893", B, undefined);
    expect(res).toMatchObject({ ok: true, data: { items: [{ id: "i1", match: "barcode" }], warnings: [{ code: "RATE_STALE" }] } });
    expect(repo.scaleBarcodeParse).not.toHaveBeenCalled();
  });

  it("a valid scale label finds the item by its scale code and returns what the label carries", async () => {
    const repo = repoWith({
      itemLookup: vi.fn(async (_c: string, q: string) => ok({ items: q === "CHEESE" ? [item("w1", "code")] : [], warnings: [] })),
      scaleBarcodeParse: vi.fn(async () => ok({ scaleCode: "42", kind: "weight", value: "1.250" })),
      itemByScaleCode: vi.fn(async () => ({ id: "w1", code: "CHEESE" })),
    });
    const res = await makeInventoryService(repo).lookup(C, "2100042012503", {});
    expect(repo.itemByScaleCode).toHaveBeenCalledWith(C, "42");
    expect(res).toMatchObject({ ok: true, data: { items: [{ id: "w1" }], scale: { scaleCode: "42", kind: "weight", value: "1.250" } } });
  });

  it("a scale label with a wrong check digit is refused, never read as an item", async () => {
    const repo = repoWith();
    const res = await makeInventoryService(repo).lookup(C, "2100042012504", {});
    expect(res).toMatchObject({ ok: true, data: { items: [], scaleRejected: true } });
    expect(repo.itemByScaleCode).not.toHaveBeenCalled();
  });

  it("an RPC refusal passes through", async () => {
    const repo = repoWith({ itemLookup: vi.fn(async () => ({ ok: false, code: "BRANCH_OUT_OF_SCOPE" })) });
    expect(await makeInventoryService(repo).lookup(C, "x", { branchId: B })).toEqual({ ok: false, code: "BRANCH_OUT_OF_SCOPE" });
  });
});

describe("writes", () => {
  it("saveItem shapes the camelCase form input into the item_upsert payload with numbers", async () => {
    const repo = repoWith();
    await makeInventoryService(repo).saveItem({
      companyId: C, code: "SUG", nameAr: "سكر", nameEn: null, kind: "stock", baseUnitId: U1, priceCurrency: "USD",
      trackBatches: false, isWeighed: false, minStock: "5", expiryAlertDays: 30,
      units: [{ unitId: U1, factor: "1", barcodes: ["111"] }, { unitId: U2, factor: "24", barcodes: [] }],
      prices: [{ priceListId: L, unitId: U1, price: "1.5" }],
    });
    expect(repo.itemUpsert).toHaveBeenCalledWith(C, {
      code: "SUG", name_ar: "سكر", name_en: null, kind: "stock", base_unit_id: U1, price_currency: "USD",
      track_batches: false, is_weighed: false, min_stock: 5, expiry_alert_days: 30,
      units: [{ unit_id: U1, factor: 1, barcodes: ["111"] }, { unit_id: U2, factor: 24, barcodes: [] }],
      prices: [{ price_list_id: L, unit_id: U1, price: 1.5 }],
    });
  });

  it("bulk price update maps the scope and percent; count asks the repository for the scope", async () => {
    const repo = repoWith();
    const svc = makeInventoryService(repo);
    await svc.bulkPrice({ companyId: C, priceListId: L, categoryId: "food", percent: "10" });
    expect(repo.itemPricesBulkUpdate).toHaveBeenCalledWith(C, { price_list_id: L, category_id: "food" }, 10, undefined);
    await svc.bulkPrice({ companyId: C, priceListId: L, percent: "10", requestId: "22222222-2222-4222-8222-222222222222" });
    expect(repo.itemPricesBulkUpdate).toHaveBeenLastCalledWith(C, { price_list_id: L }, 10, "22222222-2222-4222-8222-222222222222");
    expect(await svc.priceScopeCount(C, L, "food")).toBe(7);
    expect(repo.countPricesInScope).toHaveBeenCalledWith(C, L, ["food", "juice"]);
    await svc.priceScopeCount(C, L, undefined);
    expect(repo.countPricesInScope).toHaveBeenLastCalledWith(C, L, null);
  });

  it("import sends the rows with the request id and file name; nothing else is added", async () => {
    const repo = repoWith();
    const svc = makeInventoryService(repo);
    const rows = [{ code: "A", name_ar: "س", base_unit: "حبة" }];
    await svc.validateImport({ companyId: C, rows });
    expect(repo.importItemsValidate).toHaveBeenCalledWith(C, rows);
    await svc.applyImport({ companyId: C, rows, requestId: "r1", fileName: "items.csv" });
    expect(repo.importItemsApply).toHaveBeenCalledWith(C, { rows, request_id: "r1", file_name: "items.csv" });
  });
});
