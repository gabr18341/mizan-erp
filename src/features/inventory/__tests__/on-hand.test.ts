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
type Warehouse = { id: string; code: string; name_ar: string; name_en: string | null; is_active: boolean; kind: "normal" | "transit" };

/**
 * A fake PostgREST: every `from(table)` records its chain; awaiting it answers from the fixture, filtered by the recorded eq/in calls
 * (so a batch of item ids gets only those items' balances, as the real index lookup would).
 */
function fakeDb(fixture: { balances: Balance[]; warehouses: Warehouse[] }) {
  const reads: { table: string; calls: Call[] }[] = [];
  db.from.mockImplementation((table: string) => {
    const calls: Call[] = [];
    reads.push({ table, calls });
    const answer = () => {
      let rows: Record<string, unknown>[] = table === "stock_balances" ? fixture.balances : table === "warehouses" ? fixture.warehouses : [];
      for (const [m, col, v] of calls) {
        if (m === "eq" && col !== "company_id") rows = rows.filter((r) => r[col as string] === v);
        if (m === "in") rows = rows.filter((r) => (v as unknown[]).includes(r[col as string]));
      }
      const range = calls.find((c) => c[0] === "range");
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

const wh = (id: string, code: string, over: Partial<Warehouse> = {}): Warehouse => ({ id, code, name_ar: `مخزن ${code}`, name_en: null, is_active: true, kind: "normal", ...over });

describe("inventoryRepo.onHand: the sum of an item's balances in the member's warehouses", () => {
  it("adds up batches and warehouses, keeps the sign, and leaves the transit warehouse out", async () => {
    fakeDb({
      warehouses: [wh(W1, "A"), wh(W2, "B"), wh(WT, "TR", { kind: "transit" })],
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
    const got = await inventoryRepo.onHand(C, ["i1", "i2", "i3", "i4"]);
    expect(got.get("i1")).toBe("4");
    expect(got.get("i2")).toBe("-2.5"); // a negative balance (D2) is shown with its sign
    expect(got.get("i3")).toBe("0.3"); // decimal text, never float arithmetic
    expect(got.has("i4")).toBe(false); // no balance row: the service shows 0
  });

  it("reads in batches of at most 200 item ids and never reads stock_balances without an item filter", async () => {
    const reads = fakeDb({ warehouses: [wh(W1, "A")], balances: [{ item_id: "i449", warehouse_id: W1, batch_id: null, qty: "1" }] });
    const ids = Array.from({ length: 450 }, (_, i) => `i${i}`);
    const got = await inventoryRepo.onHand(C, ids);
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
    expect((await inventoryRepo.onHand(C, [])).size).toBe(0);
    expect(reads).toHaveLength(0);
  });
});

describe("inventoryRepo.itemWarehouseBalances: the item page's table", () => {
  it("one row per warehouse (batches added up), an inactive warehouse is kept and marked, a net zero is dropped, ordered by code", async () => {
    const reads = fakeDb({
      warehouses: [wh(W1, "B2"), wh(W2, "A1", { is_active: false, name_en: "Old store" }), wh(W3, "C3"), wh(WT, "TR", { kind: "transit" })],
      balances: [
        { item_id: "i1", warehouse_id: W1, batch_id: "b1", qty: "3" },
        { item_id: "i1", warehouse_id: W1, batch_id: "b2", qty: "2" },
        { item_id: "i1", warehouse_id: W2, batch_id: null, qty: "5.000000" },
        { item_id: "i1", warehouse_id: W3, batch_id: "b1", qty: "4" },
        { item_id: "i1", warehouse_id: W3, batch_id: "b2", qty: "-4" }, // net zero: no row
        { item_id: "i1", warehouse_id: WT, batch_id: null, qty: "9" }, // transit: not a warehouse of the table
        { item_id: "i2", warehouse_id: W1, batch_id: null, qty: "100" },
      ],
    });
    const rows = await inventoryRepo.itemWarehouseBalances(C, "i1");
    expect(rows).toEqual([
      { warehouseId: W2, code: "A1", nameAr: "مخزن A1", nameEn: "Old store", isActive: false, qty: "5" },
      { warehouseId: W1, code: "B2", nameAr: "مخزن B2", nameEn: null, isActive: true, qty: "5" },
    ]);
    // two reads: the balances of THIS item, then the warehouses by id
    expect(reads.map((r) => r.table)).toEqual(["stock_balances", "warehouses"]);
    expect(reads[0].calls).toContainEqual(["eq", "item_id", "i1"]);
    expect(reads[1].calls.find((c) => c[0] === "in")?.[1]).toBe("id");
    // the table has no cost column, and none is selected
    for (const r of reads) for (const c of r.calls) if (c[0] === "select") expect(String(c[1])).not.toMatch(/cost/);
  });

  it("an item without any balance asks for no warehouse", async () => {
    const reads = fakeDb({ warehouses: [wh(W1, "A")], balances: [] });
    expect(await inventoryRepo.itemWarehouseBalances(C, "i1")).toEqual([]);
    expect(reads.map((r) => r.table)).toEqual(["stock_balances"]);
  });
});

describe("itemsPage fills onHand", () => {
  function repoWith(rows: { id: string; kind: "stock" | "service" }[], onHand: Map<string, string>) {
    return {
      listCategories: vi.fn(async () => []),
      listItems: vi.fn(async () => ({ rows: rows.map((r) => ({ ...r, code: r.id, nameAr: r.id, basePrice: null })), next: null })),
      itemCosts: vi.fn(async () => new Map()),
      onHand: vi.fn(async () => onHand),
    } as unknown as InventoryRepo;
  }

  it("a service item has no balance (null); a stock item without a balance row is 0; only stock ids are asked", async () => {
    const repo = repoWith([{ id: "s1", kind: "stock" }, { id: "v1", kind: "service" }, { id: "s2", kind: "stock" }], new Map([["s1", "4"]]));
    const page = await makeInventoryService(repo).itemsPage(C, {}, null, { costVisible: false });
    expect(page.rows.map((r) => [r.id, r.onHand])).toEqual([["s1", "4"], ["v1", null], ["s2", "0"]]);
    expect(repo.onHand).toHaveBeenCalledWith(C, ["s1", "s2"]);
  });

  it("itemCosts is not called when costVisible is false, and the rows carry no cost key", async () => {
    const repo = repoWith([{ id: "s1", kind: "stock" }], new Map([["s1", "8"]]));
    const page = await makeInventoryService(repo).itemsPage(C, {}, null, { costVisible: false });
    expect(repo.itemCosts).not.toHaveBeenCalled();
    expect(page.rows[0]).not.toHaveProperty("cost");
    expect(page.rows[0].onHand).toBe("8");
  });
});
