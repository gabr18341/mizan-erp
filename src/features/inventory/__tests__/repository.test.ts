import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ rpc: vi.fn(), from: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc: db.rpc, from: db.from }) }));

import { afterFilter, inventoryRepo, stockRepo } from "../repository";

const C = "11111111-1111-4111-8111-111111111111";
beforeEach(() => vi.resetAllMocks());

/** A chainable query double that records calls and resolves to `result` when awaited. */
function query(result: unknown, calls: [string, ...unknown[]][]) {
  const b: Record<string, unknown> = {};
  for (const m of ["select", "eq", "in", "or", "order", "limit", "is", "range", "gt", "neq"]) {
    b[m] = (...a: unknown[]) => { calls.push([m, ...a]); return b; };
  }
  b.maybeSingle = async () => result;
  b.then = (res: (v: unknown) => void) => res(result);
  return b;
}

describe("afterFilter", () => {
  it("is a keyset condition on (name_ar, id) with quoted values", () => {
    expect(afterFilter({ name: "سكر", id: "i1" })).toBe('name_ar.gt."سكر",and(name_ar.eq."سكر",id.gt.i1)');
  });
  it("escapes quotes, backslashes, commas and parentheses inside the name", () => {
    expect(afterFilter({ name: 'a"b\\c,(d)', id: "i1" })).toBe('name_ar.gt."a\\"b\\\\c,(d)",and(name_ar.eq."a\\"b\\\\c,(d)",id.gt.i1)');
  });
});

describe("inventoryRepo RPCs", () => {
  it("calls the catalog RPCs with their exact argument names", async () => {
    db.rpc.mockResolvedValue({ data: { id: "x" }, error: null });
    await inventoryRepo.itemUpsert(C, { code: "A" });
    expect(db.rpc).toHaveBeenLastCalledWith("item_upsert", { p_company_id: C, p_item: { code: "A" } });
    await inventoryRepo.itemPricesBulkUpdate(C, { price_list_id: "l" }, 10);
    expect(db.rpc).toHaveBeenLastCalledWith("item_prices_bulk_update", { p_company_id: C, p_scope: { price_list_id: "l" }, p_percent: 10 });
    await inventoryRepo.itemPricesBulkUpdate(C, { price_list_id: "l" }, 10, "11111111-1111-4111-8111-111111111111");
    expect(db.rpc).toHaveBeenLastCalledWith("item_prices_bulk_update",
      { p_company_id: C, p_scope: { price_list_id: "l" }, p_percent: 10, p_request_id: "11111111-1111-4111-8111-111111111111" });
    await inventoryRepo.priceListUpsert(C, { name_ar: "ق" });
    expect(db.rpc).toHaveBeenLastCalledWith("price_list_upsert", { p_company_id: C, p_price_list: { name_ar: "ق" } });
    await inventoryRepo.branchPriceSet(C, "b", "l", "u", null);
    expect(db.rpc).toHaveBeenLastCalledWith("branch_price_set", { p_company_id: C, p_branch_id: "b", p_price_list_id: "l", p_item_unit_id: "u", p_price: null });
    await inventoryRepo.barcodeGenerate(C, "u", "r");
    expect(db.rpc).toHaveBeenLastCalledWith("barcode_generate_v2", { p_company_id: C, p_item_unit_id: "u", p_request_id: "r" });
    await inventoryRepo.itemCategoryUpsert(C, { name_ar: "ف" });
    expect(db.rpc).toHaveBeenLastCalledWith("item_category_upsert", { p_company_id: C, p_category: { name_ar: "ف" } });
    await inventoryRepo.unitUpsert(C, { name_ar: "ح" });
    expect(db.rpc).toHaveBeenLastCalledWith("unit_upsert", { p_company_id: C, p_unit: { name_ar: "ح" } });
    await inventoryRepo.importItemsValidate(C, [{ code: "A" }]);
    expect(db.rpc).toHaveBeenLastCalledWith("import_items_validate", { p_company_id: C, p_rows: [{ code: "A" }] });
    await inventoryRepo.importItemsApply(C, { rows: [] });
    expect(db.rpc).toHaveBeenLastCalledWith("import_items_apply", { p_company_id: C, p_rows: { rows: [] } });
    await inventoryRepo.itemLookup(C, "q", "b", undefined);
    expect(db.rpc).toHaveBeenLastCalledWith("item_lookup", { p_company_id: C, p_query: "q", p_branch_id: "b" });
    await inventoryRepo.itemLookup(C, "q", "b", "l");
    expect(db.rpc).toHaveBeenLastCalledWith("item_lookup", { p_company_id: C, p_query: "q", p_branch_id: "b", p_price_list_id: "l" });
    await inventoryRepo.scaleBarcodeParse(C, "2100042012503");
    expect(db.rpc).toHaveBeenLastCalledWith("scale_barcode_parse", { p_company_id: C, p_barcode: "2100042012503" });
  });

  it("barcode_generate returns the text, and an RPC error maps to its code and detail", async () => {
    db.rpc.mockResolvedValueOnce({ data: "0412345678905", error: null });
    expect(await inventoryRepo.barcodeGenerate(C, "u")).toMatchObject({ ok: true, data: "0412345678905" });
    db.rpc.mockResolvedValueOnce({ data: null, error: { message: "IN_USE", code: "P0001", details: '{"field":"base_unit_id","reason":"has_moves"}' }, status: 400 });
    expect(await inventoryRepo.itemUpsert(C, {})).toEqual({ ok: false, code: "IN_USE", detail: { field: "base_unit_id", reason: "has_moves" } });
  });

  it("lifts warnings out of the payload", async () => {
    db.rpc.mockResolvedValue({ data: { items: [], warnings: [{ code: "RATE_STALE" }] }, error: null });
    expect(await inventoryRepo.itemLookup(C, "q", "b")).toMatchObject({ warnings: [{ code: "RATE_STALE" }] });
  });
});

describe("inventoryRepo reads", () => {
  it("listItems pages by keyset, asks one extra row and never selects item_costs", async () => {
    const calls: [string, ...unknown[]][] = [];
    const tables: string[] = [];
    const rows = Array.from({ length: 3 }, (_, i) => ({
      id: `i${i}`, code: `C${i}`, name_ar: `n${i}`, name_en: null, kind: "stock", category_id: null, base_unit_id: "u", price_currency: "SDG",
      track_batches: false, is_weighed: false, is_active: true, min_stock: null,
    }));
    db.from.mockImplementation((t: string) => {
      tables.push(t);
      return query(t === "items" ? { data: rows, error: null } : { data: [], error: null }, calls);
    });
    const res = await inventoryRepo.listItems(C, { filters: { status: "active", kind: "stock" }, categoryIds: ["c1", "c2"], after: { name: "m", id: "i0" }, limit: 2, defaultListId: "L" });
    expect(res.rows.map((r) => r.id)).toEqual(["i0", "i1"]);
    expect(res.next).toEqual({ name: "n1", id: "i1" });
    expect(tables).not.toContain("item_costs");
    expect(calls).toContainEqual(["limit", 3]);
    expect(calls).toContainEqual(["in", "category_id", ["c1", "c2"]]);
    expect(calls).toContainEqual(["eq", "is_active", true]);
    expect(calls).toContainEqual(["eq", "kind", "stock"]);
    expect(calls).toContainEqual(["or", afterFilter({ name: "m", id: "i0" })]);
  });

  it("itemCosts reads only the given items", async () => {
    const calls: [string, ...unknown[]][] = [];
    db.from.mockImplementation(() => query({ data: [{ item_id: "i1", avg_cost_base: "10.5000000000", last_cost_base: null }], error: null }, calls));
    const m = await inventoryRepo.itemCosts(C, ["i1"]);
    expect(m.get("i1")).toEqual({ avg: "10.5", last: null });
    expect(calls).toContainEqual(["in", "item_id", ["i1"]]);
  });

  it("a big page (the Excel export reads 500 at a time) asks its costs and prices in groups of 50 ids: a short address, under 1000 rows each", async () => {
    const ids = Array.from({ length: 120 }, (_, i) => `i${i}`);
    const calls: [string, ...unknown[]][] = [];
    db.from.mockImplementation(() => query({ data: [], error: null }, calls));
    await inventoryRepo.itemCosts(C, ids);
    const asked = calls.filter((c) => c[0] === "in").map((c) => (c[2] as string[]).length);
    expect(asked).toEqual([50, 50, 20]);
    // a page of the screen (50) is still one read
    calls.length = 0;
    await inventoryRepo.itemCosts(C, ids.slice(0, 50));
    expect(calls.filter((c) => c[0] === "in")).toHaveLength(1);
  });

  it("a failed read throws a generic error", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    db.from.mockImplementation(() => query({ data: null, error: { code: "42501" } }, []));
    await expect(inventoryRepo.listCategories(C)).rejects.toThrow("read failed: item_categories");
  });
});

describe("the count's review and late sales (T014): the database's own figures", () => {
  it("asks stock_count_review for the review, never the lines or the balances", async () => {
    db.rpc.mockResolvedValue({ data: { lines: [], warnings: [] }, error: null });
    expect(await stockRepo.countReview(C, "k")).toMatchObject({ ok: true });
    expect(db.rpc).toHaveBeenLastCalledWith("stock_count_review", { p_company_id: C, p_count_id: "k" });
    expect(db.from).not.toHaveBeenCalled();
  });
  it("reads the late sales, and a refused read is a failed page, not «none»", async () => {
    db.rpc.mockResolvedValue({ data: { counts: [{ count_id: "k", number: "CNT-1", warehouse_id: "w", branch_id: "b", sales: 2, sold_from: "t1", sold_to: "t2", items: [{ item_id: "i", qty: 5 }] }] }, error: null });
    expect(await stockRepo.lateCounts(C)).toEqual([{ countId: "k", number: "CNT-1", warehouseId: "w", branchId: "b", sales: 2, soldFrom: "t1", soldTo: "t2", items: [{ itemId: "i", qty: "5" }] }]);
    vi.spyOn(console, "error").mockImplementation(() => {});
    db.rpc.mockResolvedValue({ data: null, error: { code: "42501", message: "x" } });
    await expect(stockRepo.lateCounts(C)).rejects.toThrow("read failed: stock_count_late_sales");
  });
});

// T013, fix round 2 (R2): the note may be in the database although no answer came from it
describe("receiptNotePost: an answer that is not the database's own is a lost one", () => {
  const post = async (error: object, status: number) => {
    db.rpc.mockResolvedValue({ data: null, error, status });
    return stockRepo.receiptNotePost(C, {});
  };
  beforeEach(() => { vi.spyOn(console, "error").mockImplementation(() => {}); });
  it.each([
    ["the gateway's page (504)", { message: "<html>gateway</html>" }, 504],
    ["a gateway's own JSON", { message: "upstream timed out" }, 502],
    ["a cut connection, whatever code the socket gives it", { message: "TypeError: fetch failed", code: "EPIPE", details: "x" }, 0],
    ["the API lost the database", { message: "Database client error", code: "PGRST001", details: null }, 503],
    ["the database's connection broke", { message: "terminating connection", code: "57P01", details: null }, 500],
  ])("%s", async (_, error, status) => {
    expect(await post(error, status)).toEqual({ ok: false, code: "UNKNOWN", detail: { reason: "network" } });
  });
  it.each([
    ["an error of the database: all of it was undone", { message: "deadlock detected", code: "40P01", details: null }, 500, { ok: false, code: "UNKNOWN" }],
    ["a refusal", { message: "NOT_FOUND", code: "P0001", details: null }, 400, { ok: false, code: "NOT_FOUND" }],
    ["too many requests", { message: "x", details: null }, 429, { ok: false, code: "RATE_LIMITED" }],
  ])("not %s", async (_, error, status, answer) => {
    expect(await post(error, status)).toEqual(answer);
  });
  it("any other RPC answers as before", async () => {
    db.rpc.mockResolvedValue({ data: null, error: { message: "<html>gateway</html>" }, status: 504 });
    expect(await stockRepo.receiptNoteReverse(C, C, "x", C)).toEqual({ ok: false, code: "UNKNOWN" });
  });
});

// P2-20: «none of the purchase's notes is of this request» holds only when it is this purchase, in this company, that was looked into
describe("the notes of a purchase and what is in one", () => {
  it("reads one purchase of one company, each note with its request; its goods by name and quantity, no cost", async () => {
    const calls: [string, ...unknown[]][] = [];
    db.from.mockReturnValue(query({ data: [{ id: "n", number: "GRN-1", status: "posted", client_request_id: "r" }], error: null }, calls));
    expect(await stockRepo.receiptRequests(C, "inv")).toEqual([{ id: "n", label: "GRN-1", status: "posted", requestId: "r" }]);
    expect(db.from).toHaveBeenLastCalledWith("receipt_notes");
    expect(calls.filter(([m]) => m === "eq")).toEqual([["eq", "company_id", C], ["eq", "invoice_id", "inv"]]);
    calls.length = 0;
    db.from.mockReturnValue(query({ data: [{ line_no: 1, qty: 6, items: { name_ar: "أرز", name_en: null }, units: { name_ar: "حبة", name_en: "pc" } }], error: null }, calls));
    expect(await stockRepo.receiptGoods(C, "n")).toEqual([{ nameAr: "أرز", nameEn: null, qty: "6", unitAr: "حبة", unitEn: "pc" }]);
    expect(calls.filter(([m]) => m === "eq")).toEqual([["eq", "company_id", C], ["eq", "note_id", "n"]]);
    expect(String(calls.find(([m]) => m === "select")![1])).not.toMatch(/cost|amount|value/);
  });
});
