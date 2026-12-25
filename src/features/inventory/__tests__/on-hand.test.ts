import { beforeEach, describe, expect, it, vi } from "vitest";

// T007 Task 6 (G): an item's stock on hand in the items list and per warehouse on the item page. stock_balances is read under RLS with
// the member's own session (its policy shows the warehouses of the member's branches only); the transit warehouse is not "on hand".
const db = vi.hoisted(() => ({ rpc: vi.fn(), from: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc: db.rpc, from: db.from }) }));

import { inventoryRepo } from "../repository";
import type { InventoryRepo } from "../repository";
import { makeInventoryService } from "../service";

const C = "11111111-1111-4111-8111-111111111111";
const W1 = "aaaaaaaa-0000-4000-8000-000000000001";
const W2 = "aaaaaaaa-0000-4000-8000-000000000002";
const W3 = "aaaaaaaa-0000-4000-8000-000000000003";
const WT = "aaaaaaaa-0000-4000-8000-00000000000f";
beforeEach(() => vi.resetAllMocks());

type Call = [string, ...unknown[]];
type Balance = { item_id: string; warehouse_id: string; batch_id: string | null; qty: number | string };
type Warehouse = { id: string; code: string; name_ar: string; name_en: string | null; is_active: boolean; kind: "normal" | "transit"; branch_id: string | null; is_default_sales: boolean };

/**
 * A fake PostgREST: every `from(table)` records its chain; awaiting it answers from the fixture, filtered by the recorded eq/in calls
 * (so a batch of item ids gets only those items' balances, as the real index lookup would).
 */
function fakeDb(fixture: { balances: Balance[]; warehouses: Warehouse[]; reserved?: { item_id: string; warehouse_id: string; qty: number | string }[]; balancePage?: (from: number, to: number) => Balance[] }) {
  const reads: { table: string; calls: Call[] }[] = [];
  db.from.mockImplementation((table: string) => {
    const calls: Call[] = [];
    reads.push({ table, calls });
    const answer = () => {
      let rows: Record<string, unknown>[] = table === "stock_balances" ? fixture.balances : table === "warehouses" ? fixture.warehouses : table === "stock_reserved" ? fixture.reserved ?? [] : [];
      const range = calls.find((c) => c[0] === "range");
      if (table === "stock_balances" && fixture.balancePage && range) return { data: fixture.balancePage(range[1] as number, range[2] as number), error: null };
      for (const [m, col, v] of calls) {
        if (m === "eq" && col !== "company_id") rows = rows.filter((r) => r[col as string] === v);
        if (m === "neq") rows = rows.filter((r) => Number(r[col as string]) !== v);
        if (m === "in") rows = rows.filter((r) => (v as unknown[]).includes(r[col as string]));
      }
      if (range) rows = rows.slice(range[1] as number, (range[2] as number) + 1);
      return { data: rows, error: null };
    };
    const b: Record<string, unknown> = {};
    for (const m of ["select", "eq", "in", "neq", "order", "limit", "range", "gt"]) b[m] = (...a: unknown[]) => { calls.push([m, ...a]); return b; };
    b.then = (res: (v: unknown) => void) => res(answer());
    return b;
  });
  return reads;
}

const BR1 = "bbbbbbbb-0000-4000-8000-000000000001";
const BR2 = "bbbbbbbb-0000-4000-8000-000000000002";
const wh = (id: string, code: string, over: Partial<Warehouse> = {}): Warehouse => ({
  id, code, name_ar: `مخزن ${code}`, name_en: null, is_active: true, kind: "normal", branch_id: BR1, is_default_sales: false, ...over,
});
const TRANSIT = (): Warehouse => wh(WT, "TR", { kind: "transit", branch_id: null });
/** The scope as the service builds it: every warehouse the member sees (null), or the chosen branch's. */
const scopeOf = (branchId: string | null = null) => inventoryRepo.warehouseScope(C, branchId);

describe("inventoryRepo.onHand: the sum of an item's balances in the member's warehouses", () => {
  it("adds up batches and warehouses, keeps the sign, and leaves the transit warehouse out", async () => {
    fakeDb({
      warehouses: [wh(W1, "A"), wh(W2, "B"), TRANSIT()],
      balances: [
        { item_id: "i1", warehouse_id: W1, batch_id: "b1", qty: "3.000000" },
        { item_id: "i1", warehouse_id: W1, batch_id: "b2", qty: 2 },
        { item_id: "i1", warehouse_id: W2, batch_id: null, qty: "-1.000000" },
        { item_id: "i1", warehouse_id: WT, batch_id: null, qty: "7" }, // in transit: not on hand
        { item_id: "i2", warehouse_id: W1, batch_id: null, qty: "-2.5" },
        { item_id: "i3", warehouse_id: W1, batch_id: null, qty: "0.1" },
        { item_id: "i3", warehouse_id: W2, batch_id: null, qty: "0.2" },
      ],
    });
    const got = await inventoryRepo.onHand(C, ["i1", "i2", "i3", "i4"], await scopeOf());
    expect(got.get("i1")).toBe("4");
    expect(got.get("i2")).toBe("-2.5"); // a negative balance (D2) is shown with its sign
    expect(got.get("i3")).toBe("0.3"); // decimal text, never float arithmetic
    expect(got.has("i4")).toBe(false); // no balance row: the service shows 0
  });

  it("reads in batches of at most 200 item ids and never reads stock_balances without an item filter", async () => {
    const reads = fakeDb({ warehouses: [wh(W1, "A")], balances: [{ item_id: "i449", warehouse_id: W1, batch_id: null, qty: "1" }] });
    const ids = Array.from({ length: 450 }, (_, i) => `i${i}`);
    const got = await inventoryRepo.onHand(C, ids, await scopeOf());
    expect(got.get("i449")).toBe("1");
    const balanceReads = reads.filter((r) => r.table === "stock_balances");
    expect(balanceReads.length).toBe(3);
    for (const r of balanceReads) {
      const inItem = r.calls.filter((c) => c[0] === "in" && c[1] === "item_id");
      expect(inItem).toHaveLength(1);
      expect((inItem[0][2] as string[]).length).toBeLessThanOrEqual(200);
      expect(r.calls).toContainEqual(["eq", "company_id", C]);
    }
    for (const r of reads) for (const c of r.calls) if (c[0] === "in") expect((c[2] as unknown[]).length).toBeLessThanOrEqual(200);
  });

  it("asks nothing for an empty page", async () => {
    const reads = fakeDb({ warehouses: [], balances: [] });
    const scope = await scopeOf();
    expect((await inventoryRepo.onHand(C, [], scope)).size).toBe(0);
    expect(reads.filter((r) => r.table === "stock_balances")).toHaveLength(0);
  });
});

describe("inventoryRepo.itemWarehouseBalances: the item page's table", () => {
  it("one row per warehouse (batches added up), an inactive warehouse is kept and marked, a net zero is dropped, ordered by code", async () => {
    const reads = fakeDb({
      warehouses: [wh(W1, "B2"), wh(W2, "A1", { is_active: false, name_en: "Old store" }), wh(W3, "C3"), TRANSIT()],
      balances: [
        { item_id: "i1", warehouse_id: W1, batch_id: "b1", qty: "3" },
        { item_id: "i1", warehouse_id: W1, batch_id: "b2", qty: "2" },
        { item_id: "i1", warehouse_id: W2, batch_id: null, qty: "5.000000" },
        { item_id: "i1", warehouse_id: W3, batch_id: "b1", qty: "4" },
        { item_id: "i1", warehouse_id: W3, batch_id: "b2", qty: "-4" }, // net zero: no row
        { item_id: "i1", warehouse_id: WT, batch_id: null, qty: "9" }, // transit: not a warehouse of the table
        { item_id: "i2", warehouse_id: W1, batch_id: null, qty: "100" },
      ],
      reserved: [{ item_id: "i1", warehouse_id: W2, qty: "2.000000" }, { item_id: "i1", warehouse_id: W3, qty: 1.5 }, { item_id: "i2", warehouse_id: W1, qty: "7" }],
    });
    const rows = await inventoryRepo.itemWarehouseBalances(C, "i1", null);
    expect(rows).toEqual([
      { warehouseId: W2, code: "A1", nameAr: "مخزن A1", nameEn: "Old store", isActive: false, qty: "5", reserved: "2" },
      { warehouseId: W1, code: "B2", nameAr: "مخزن B2", nameEn: null, isActive: true, qty: "5", reserved: "0" },
      // T012: nothing is in it, and something was sold from it and is not delivered
      { warehouseId: W3, code: "C3", nameAr: "مخزن C3", nameEn: null, isActive: true, qty: "0", reserved: "1.5" },
    ]);
    // three reads side by side: the scope's warehouses and the balances of THIS item (zero rows not read)
    expect(reads.map((r) => r.table).sort()).toEqual(["stock_balances", "stock_reserved", "warehouses"]);
    const bal = reads.find((r) => r.table === "stock_balances")!;
    expect(bal.calls).toContainEqual(["eq", "item_id", "i1"]);
    expect(bal.calls).toContainEqual(["neq", "qty", 0]);
    // the table has no cost column, and none is selected
    for (const r of reads) for (const c of r.calls) if (c[0] === "select") expect(String(c[1])).not.toMatch(/cost/);
  });

  it("an item without any balance gives no row", async () => {
    fakeDb({ warehouses: [wh(W1, "A")], balances: [] });
    expect(await inventoryRepo.itemWarehouseBalances(C, "i1", null)).toEqual([]);
  });
});

describe("branch scope (fix round 1: the shell's branch, as the inventory reports)", () => {
  const fixture = () => ({
    warehouses: [wh(W1, "MAIN"), wh(W2, "KH", { branch_id: BR2 }), TRANSIT()],
    balances: [
      { item_id: "i1", warehouse_id: W1, batch_id: null, qty: "5" },
      { item_id: "i1", warehouse_id: W2, batch_id: null, qty: "3" },
    ],
  });

  it("no branch chosen: every warehouse the member sees (the transit one is not a warehouse of the scope)", async () => {
    fakeDb(fixture());
    const scope = await scopeOf(null);
    expect([...scope.warehouses.keys()].sort()).toEqual([W1, W2].sort());
    expect((await inventoryRepo.onHand(C, ["i1"], scope)).get("i1")).toBe("8");
    expect((await inventoryRepo.itemWarehouseBalances(C, "i1", null)).map((r) => [r.code, r.qty])).toEqual([["KH", "3"], ["MAIN", "5"]]);
  });

  it("a chosen branch: its warehouses only, in the list total, the item table, and the balances read itself", async () => {
    const reads = fakeDb(fixture());
    const scope = await scopeOf(BR2);
    expect((await inventoryRepo.onHand(C, ["i1"], scope)).get("i1")).toBe("3");
    const bal = reads.filter((r) => r.table === "stock_balances").pop()!;
    expect(bal.calls).toContainEqual(["in", "warehouse_id", [W2]]);
    expect(await inventoryRepo.itemWarehouseBalances(C, "i1", BR2)).toEqual([
      { warehouseId: W2, code: "KH", nameAr: "مخزن KH", nameEn: null, isActive: true, qty: "3", reserved: "0" },
    ]);
  });

  it("a branch with no warehouse the member sees reads no balance at all", async () => {
    const reads = fakeDb(fixture());
    const scope = await scopeOf("cccccccc-0000-4000-8000-000000000009");
    expect((await inventoryRepo.onHand(C, ["i1"], scope)).size).toBe(0);
    expect(reads.filter((r) => r.table === "stock_balances")).toHaveLength(0);
  });
});

describe("zero rows and the row cap (fix round 1)", () => {
  it("both balance reads skip zero rows (qty <> 0): a batch that went to zero is not read", async () => {
    const reads = fakeDb({
      warehouses: [wh(W1, "A")],
      balances: [{ item_id: "i1", warehouse_id: W1, batch_id: "b1", qty: "0" }, { item_id: "i1", warehouse_id: W1, batch_id: "b2", qty: "2" }],
    });
    expect((await inventoryRepo.onHand(C, ["i1"], await scopeOf())).get("i1")).toBe("2");
    await inventoryRepo.itemWarehouseBalances(C, "i1", null);
    const bal = reads.filter((r) => r.table === "stock_balances");
    expect(bal).toHaveLength(2);
    for (const r of bal) expect(r.calls).toContainEqual(["neq", "qty", 0]);
  });

  it("a read past 10,000 rows fails loudly instead of returning a partial total", async () => {
    const full = (from: number, to: number) => Array.from({ length: to - from + 1 }, () => ({ item_id: "i1", warehouse_id: W1, batch_id: null, qty: "1" }));
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    fakeDb({ warehouses: [wh(W1, "A")], balances: [], balancePage: full });
    await expect(inventoryRepo.onHand(C, ["i1"], await scopeOf())).rejects.toThrow(/read failed: stock_balances/);
    await expect(inventoryRepo.itemWarehouseBalances(C, "i1", null)).rejects.toThrow(/read failed: stock_balances/);
    expect(error).toHaveBeenCalledWith("read failed", { what: "stock_balances", code: "row_cap" });
    error.mockRestore();
  });

  it("exactly 10,000 rows is complete: one more empty page is read and the total is whole", async () => {
    const pages = (from: number, to: number) => (from >= 10_000 ? [] : Array.from({ length: to - from + 1 }, () => ({ item_id: "i1", warehouse_id: W1, batch_id: null, qty: "1" })));
    fakeDb({ warehouses: [wh(W1, "A")], balances: [], balancePage: pages });
    expect((await inventoryRepo.onHand(C, ["i1"], await scopeOf())).get("i1")).toBe("10000");
  });
});

describe("itemsPage fills onHand", () => {
  function repoWith(rows: { id: string; kind: "stock" | "service" }[], onHand: Map<string, string>) {
    const page = rows.map((r) => ({ ...r, code: r.id, nameAr: r.id, basePrice: null }));
    return {
      listCategories: vi.fn(async () => []),
      listItems: vi.fn(async (_c: string, o: { alongside?: (p: { id: string; kind: string }[]) => Promise<unknown> }) =>
        ({ rows: page, next: null, ...(o.alongside ? { extra: await o.alongside(page.map((r) => ({ id: r.id, kind: r.kind }))) } : {}) })),
      itemCosts: vi.fn(async () => new Map()),
      onHand: vi.fn(async () => onHand),
      reserved: vi.fn(async () => new Map<string, Map<string, string>>()),
      warehouseScope: vi.fn(async (_c: string, branchId: string | null) => ({ branchId, warehouses: new Map() })),
    } as unknown as InventoryRepo;
  }

  it("a service item has no balance (null); a stock item without a balance row is 0; only stock ids are asked", async () => {
    const repo = repoWith([{ id: "s1", kind: "stock" }, { id: "v1", kind: "service" }, { id: "s2", kind: "stock" }], new Map([["s1", "4"]]));
    const page = await makeInventoryService(repo).itemsPage(C, {}, null, { costVisible: false });
    expect(page.rows.map((r) => [r.id, r.onHand])).toEqual([["s1", "4"], ["v1", null], ["s2", "0"]]);
    expect(repo.onHand).toHaveBeenCalledWith(C, ["s1", "s2"], { branchId: null, warehouses: new Map() });
  });

  it("itemCosts is not called when costVisible is false, and the rows carry no cost key", async () => {
    const repo = repoWith([{ id: "s1", kind: "stock" }], new Map([["s1", "8"]]));
    const page = await makeInventoryService(repo).itemsPage(C, {}, null, { costVisible: false });
    expect(repo.itemCosts).not.toHaveBeenCalled();
    expect(page.rows[0]).not.toHaveProperty("cost");
    expect(page.rows[0].onHand).toBe("8");
  });

  it("the scope is the shell's branch and is asked before the page is read; quantities and cost run alongside the page", async () => {
    const repo = repoWith([{ id: "s1", kind: "stock" }], new Map([["s1", "3"]]));
    const page = await makeInventoryService(repo).itemsPage(C, {}, null, { costVisible: true, branchId: BR2 });
    expect(repo.warehouseScope).toHaveBeenCalledWith(C, BR2);
    expect(vi.mocked(repo.warehouseScope).mock.invocationCallOrder[0]).toBeLessThan(vi.mocked(repo.listItems).mock.invocationCallOrder[0]);
    expect(vi.mocked(repo.listItems).mock.calls[0][1]).toHaveProperty("alongside");
    expect(page.rows[0]).toMatchObject({ onHand: "3", cost: null });
  });
});
