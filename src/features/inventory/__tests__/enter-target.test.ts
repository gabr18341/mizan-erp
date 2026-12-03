import { describe, expect, it } from "vitest";
import type { LookupItem } from "@/types/inventory";
import { enterTarget } from "../components/enter-target";

const item = (id: string, match: LookupItem["match"]) => ({ id, match }) as LookupItem;

describe("enterTarget: a fast scan + Enter opens the item of THAT scan", () => {
  it("opens the single hit, or the first barcode/code match", () => {
    expect(enterTarget("111", { query: "111", items: [item("a", "name")] })).toBe("a");
    expect(enterTarget("111", { query: "111", items: [item("a", "barcode"), item("b", "name")] })).toBe("a");
    expect(enterTarget("sug", { query: "sug", items: [item("a", "code"), item("b", "name")] })).toBe("a");
  });
  it("opens nothing for several name matches or none", () => {
    expect(enterTarget("sug", { query: "sug", items: [item("a", "name"), item("b", "name")] })).toBeNull();
    expect(enterTarget("sug", { query: "sug", items: [] })).toBeNull();
  });
  it("ignores an answer that belongs to an earlier query (out-of-order or stale)", () => {
    expect(enterTarget("222", { query: "111", items: [item("a", "barcode")] })).toBeNull();
    expect(enterTarget("222", undefined)).toBeNull();
  });
  it("compares trimmed text", () => {
    expect(enterTarget(" 111 ", { query: "111", items: [item("a", "barcode")] })).toBe("a");
  });
});
