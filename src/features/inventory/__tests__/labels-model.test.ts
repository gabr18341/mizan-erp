import { describe, expect, it } from "vitest";
import { LABEL_LAYOUTS } from "@/lib/inventory/label-layout";
import { branchesFor, labelSummaryKey, normalizeSigned, parseCount, repriceEntries } from "../components/labels-model";

const e = (id: string, price: string | null) => ({ itemUnitId: id, code: id, name: id, unitName: "حبة", barcodes: [], price, qty: "1" });

describe("label quantities", () => {
  it("reads Latin and Arabic digits, rounds down, never negative, caps at 1000", () => {
    expect(parseCount("3")).toBe(3);
    expect(parseCount("٣")).toBe(3);
    expect(parseCount("2.9")).toBe(2);
    expect(parseCount("-4")).toBe(0);
    expect(parseCount("")).toBe(0);
    expect(parseCount("abc")).toBe(0);
    expect(parseCount("999999")).toBe(1000);
  });
});

describe("re-pricing after the price list or the branch changed (m-1, N-1)", () => {
  it("takes the new price for every entry the server answered", () => {
    const r = repriceEntries([e("a", "100"), e("b", "200")], new Map([["a", "110"], ["b", null]]));
    expect(r.entries.map((x) => x.price)).toEqual(["110", null]);
    expect(r.missing).toEqual([]);
  });
  it("an entry the answer did not contain loses its old price (never keeps a stale one) and is reported", () => {
    const r = repriceEntries([e("a", "100"), e("b", "200")], new Map([["a", "110"]]));
    expect(r.entries.map((x) => x.price)).toEqual(["110", null]);
    expect(r.missing.map((x) => x.itemUnitId)).toEqual(["b"]);
  });
});

describe("which branches the labels screen offers (N-1)", () => {
  const b = (id: string, active: boolean) => ({ id, nameAr: id, nameEn: null, isActive: active });
  it("only active branches, in order; the first is the default", () => {
    const r = branchesFor([b("x", false), b("m", true), b("n", true)]);
    expect(r.map((x) => x.id)).toEqual(["m", "n"]);
  });
  it("no branch at all gives an empty list (the list price is used)", () => {
    expect(branchesFor([])).toEqual([]);
  });
});

describe("the summary line", () => {
  it("a roll says labels only; a sheet says labels and pages", () => {
    expect(labelSummaryKey(LABEL_LAYOUTS["roll-50x30"])).toBe("summaryRoll");
    expect(labelSummaryKey(LABEL_LAYOUTS["a4-3x8"])).toBe("summary");
  });
});

describe("offset text", () => {
  it("keeps a leading minus, turns Arabic digits into Latin and keeps one dot", () => {
    expect(normalizeSigned("-٣٫٥")).toBe("-3.5");
    expect(normalizeSigned("2")).toBe("2");
    expect(normalizeSigned("−1.2.3")).toBe("-1.23");
    expect(normalizeSigned("")).toBe("");
    expect(normalizeSigned("-")).toBe("-");
  });
});
