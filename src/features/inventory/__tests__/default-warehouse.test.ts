import { describe, expect, it } from "vitest";
import { defaultWarehouseId } from "../components/stock/default-warehouse";
import type { WarehouseOption } from "@/types/stock";

const MAIN = "b-main", KH = "b-kh", OLD = "b-old";
const branches = [
  { id: KH, code: "KH", isActive: true, createdAt: "2026-12-02T10:00:00Z" },
  { id: MAIN, code: "MAIN", isActive: true, createdAt: "2026-12-01T09:00:00Z" },
];
const wh = (id: string, code: string, branchId: string, isDefaultSales?: true): WarehouseOption => ({ id, code, nameAr: code, nameEn: null, branchId, ...(isDefaultSales ? { isDefaultSales } : {}) });
// as the repository lists them: by code
const warehouses = [wh("w-kh", "KH", KH, true), wh("w-main-b", "BACK", MAIN), wh("w-main", "MAIN", MAIN, true)];

describe("the warehouse a new stock document starts in (O36)", () => {
  it("all branches: the main branch's default sales warehouse, not the first warehouse by code", () => {
    expect(defaultWarehouseId(warehouses, branches, null)).toBe("w-main");
  });
  it("a specific branch in the shell: that branch's default sales warehouse (unchanged choice of branch)", () => {
    expect(defaultWarehouseId(warehouses, branches, KH)).toBe("w-kh");
    expect(defaultWarehouseId(warehouses, branches, MAIN)).toBe("w-main");
  });
  it("a branch whose default warehouse is not marked: its first warehouse", () => {
    expect(defaultWarehouseId([wh("w1", "A1", MAIN), wh("w2", "A2", MAIN)], branches, null)).toBe("w1");
  });
  it("a member without the main branch: the oldest of his own branches", () => {
    expect(defaultWarehouseId([wh("w-kh", "KH", KH, true)], [branches[0]], null)).toBe("w-kh");
    const two = [{ id: OLD, code: "ZZ", isActive: true, createdAt: "2026-12-01T00:00:00Z" }, branches[0]];
    expect(defaultWarehouseId([wh("w-kh", "KH", KH, true), wh("w-old", "ZZ", OLD, true)], two, null)).toBe("w-old");
  });
  it("the main branch stopped: the next by the same rule", () => {
    expect(defaultWarehouseId(warehouses, [branches[0], { ...branches[1], isActive: false }], null)).toBe("w-kh");
  });
  it("the document's branch has no warehouse: none, never another branch's (T007c round 2)", () => {
    expect(defaultWarehouseId([wh("w-kh", "KH", KH, true)], branches, null)).toBe("");
    expect(defaultWarehouseId([wh("w-main", "MAIN", MAIN, true)], branches, KH)).toBe("");
  });
  it("nothing to choose: empty", () => {
    expect(defaultWarehouseId([], branches, null)).toBe("");
  });
});
