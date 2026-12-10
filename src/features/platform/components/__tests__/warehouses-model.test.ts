import { describe, expect, it } from "vitest";
import type { WarehouseRow } from "@/types/platform";
import { changedWarehouseFields, CODE_PATTERN, groupByBranch, isDuplicateCode } from "../warehouses-model";

const branch = (id: string, nameAr: string, isActive = true) => ({ id, code: id.toUpperCase(), nameAr, nameEn: null, isActive });
const wh = (id: string, branchId: string, over: Partial<WarehouseRow> = {}): WarehouseRow =>
  ({ id, branchId, code: id.toUpperCase(), nameAr: `مخزن ${id}`, nameEn: null, isDefaultSales: false, isActive: true, ...over });

describe("groupByBranch", () => {
  const branches = [branch("a", "الرئيسي"), branch("b", "الخرطوم"), branch("c", "قديم", false)];
  const ws = [wh("w1", "b", { isDefaultSales: true }), wh("w2", "a"), wh("w3", "b")];

  it("one group per branch in the shell's order, warehouses kept in the given order, a branch without warehouses still listed", () => {
    const g = groupByBranch(branches, ws, null);
    expect(g.map((x) => [x.branch.id, x.warehouses.map((w) => w.id)])).toEqual([["a", ["w2"]], ["b", ["w1", "w3"]], ["c", []]]);
  });

  it("the current branch (R42) shows that branch only", () => {
    expect(groupByBranch(branches, ws, "b").map((x) => x.branch.id)).toEqual(["b"]);
  });

  it("an unknown current branch is not trusted: all groups", () => {
    expect(groupByBranch(branches, ws, "zzz")).toHaveLength(3);
  });

  it("a warehouse of a branch the shell does not list is not dropped silently: it gets its own group at the end", () => {
    const g = groupByBranch(branches, [...ws, wh("w9", "gone")], null);
    expect(g.at(-1)?.branch.id).toBe("gone");
    expect(g.at(-1)?.warehouses.map((w) => w.id)).toEqual(["w9"]);
  });
});

describe("isDuplicateCode", () => {
  it("true only for DUPLICATE on the code field", () => {
    expect(isDuplicateCode({ ok: false, code: "DUPLICATE", detail: { field: "code" } })).toBe(true);
    expect(isDuplicateCode({ ok: false, code: "DUPLICATE" })).toBe(true);
    expect(isDuplicateCode({ ok: false, code: "DUPLICATE", detail: { field: "name_ar" } })).toBe(false);
    expect(isDuplicateCode({ ok: false, code: "VALIDATION_FAILED" })).toBe(false);
    expect(isDuplicateCode(undefined)).toBe(false);
  });
});

describe("CODE_PATTERN", () => {
  it("is the RPC's rule: 1-20 Latin letters, digits, underscore, hyphen", () => {
    const re = new RegExp(`^${CODE_PATTERN}$`);
    for (const ok of ["W1", "KH-2", "main_store", "A".repeat(20)]) expect(re.test(ok)).toBe(true);
    for (const bad of ["", "a b", "مخزن", "A".repeat(21), "a.b"]) expect(re.test(bad)).toBe(false);
  });
});

describe("changedWarehouseFields (M3: an edit sends only what changed)", () => {
  const row = { code: "MAIN", nameAr: "المخزن الرئيسي", nameEn: "Main store" as string | null, isDefaultSales: true, isActive: true };
  const same = { code: "MAIN", nameAr: "المخزن الرئيسي", nameEn: "Main store", isDefaultSales: true, isActive: true };

  it("nothing typed differently sends nothing", () => {
    expect(changedWarehouseFields(row, same)).toEqual({});
  });
  it("only the changed field is sent (a stale snapshot cannot take back another session's change to the others)", () => {
    expect(changedWarehouseFields(row, { ...same, nameAr: "المخزن الأول" })).toEqual({ nameAr: "المخزن الأول" });
    expect(changedWarehouseFields(row, { ...same, isActive: false })).toEqual({ isActive: false });
    expect(changedWarehouseFields({ ...row, isDefaultSales: false }, { ...same, isDefaultSales: true })).toEqual({ isDefaultSales: true });
  });
  it("trims, and an emptied English name is sent as null; an absent one stays unchanged", () => {
    expect(changedWarehouseFields(row, { ...same, code: " MAIN ", nameEn: "  " })).toEqual({ nameEn: null });
    expect(changedWarehouseFields({ ...row, nameEn: null }, { ...same, nameEn: "" })).toEqual({});
  });
});
