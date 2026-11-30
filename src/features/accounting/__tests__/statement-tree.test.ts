import { describe, expect, it } from "vitest";
import type { StatementRow } from "@/types/accounting";
import { treeRows } from "../components/statement-tree";

const row = (id: string, parent: string | null, code: string, isGroup: boolean, extra: Partial<StatementRow> = {}): StatementRow => ({
  account_id: id, parent_id: parent, code, name_ar: code, name_en: null, type: "asset", is_group: isGroup,
  level: code.length, system_key: null, balance: 0, ...extra,
});

describe("treeRows (statement tree by parent_id)", () => {
  // Branch balance sheet of a branch that owes another one: 1155 leaves 115 and is reported under 21 as a liability.
  const rows: StatementRow[] = [
    row("a1", null, "1", true),
    row("a11", "a1", "11", true),
    row("a111", "a11", "111", true),
    row("a1111", "a111", "1111", false, { balance: 900 }),
    row("l2", null, "2", true, { type: "liability" }),
    row("l21", "l2", "21", true, { type: "liability" }),
    row("l211", "l21", "211", true, { type: "liability" }),
    row("l2111", "l211", "2111", false, { type: "liability", balance: 300 }),
    row("ib", "l21", "1155", false, { type: "liability", balance: 100, reclassified: true, system_key: "interbranch" }),
    row("e3", null, "3", true, { type: "equity" }),
  ];

  it("puts the reclassified 1155 under 21 at depth 2 (by parent, not by its 4-digit code)", () => {
    const t = treeRows(rows);
    const ib = t.find((x) => x.row.account_id === "ib")!;
    expect(ib.depth).toBe(2);
    const codes = t.map((x) => x.row.code);
    expect(codes.indexOf("1155")).toBeGreaterThan(codes.indexOf("2111"));
    expect(codes.indexOf("1155")).toBeLessThan(codes.indexOf("3"));
    expect(codes.indexOf("1155")).toBeGreaterThan(codes.indexOf("21"));
    // nothing of 1155 under assets, and its amount stays positive
    const assets = t.slice(0, codes.indexOf("2"));
    expect(assets.some((x) => x.row.code === "1155")).toBe(false);
    expect(ib.row.balance).toBeGreaterThan(0);
  });

  it("keeps every row exactly once and the depths of the ordinary chart", () => {
    const t = treeRows(rows);
    expect(t).toHaveLength(rows.length);
    expect(t.find((x) => x.row.code === "1111")!.depth).toBe(3);
    expect(t.find((x) => x.row.code === "3")!.depth).toBe(0);
  });

  it("treats a row whose parent is not in the result (level filter) as a root", () => {
    const t = treeRows([row("x", "missing", "52", true), row("y", "x", "521", false)]);
    expect(t.map((r) => [r.row.code, r.depth])).toEqual([["52", 0], ["521", 1]]);
  });
});
