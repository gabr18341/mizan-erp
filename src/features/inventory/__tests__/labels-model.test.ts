import { describe, expect, it } from "vitest";
import { LABEL_LAYOUTS } from "@/lib/inventory/label-layout";
import { branchesFor, labelSummaryKey, normalizeSigned, parseCount, repriceEntries } from "../components/labels-model";

const e = (id: string, price: string | null) => ({ itemUnitId: id, code: id, name: id, unitName: "حبة", barcodes: [], price, qty: "1" });

describe("label quantities", () => {
  it("reads Latin and Arabic digits, rounds down, never negative, caps at 1000", () => {
    expect(parseCount("3")).toBe(3);
    expect(parseCount("٣")).toBe(3);
    expect(parseCount("2.9")).toBe(0); // R41a: a count is whole; a fraction is refused, not rounded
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
    expect(normalizeSigned("−1.2.3")).toBe("-1.2.3"); // kept as typed: the field shows the error
    expect(normalizeSigned("")).toBe("");
    expect(normalizeSigned("-")).toBe("-");
  });
});

import { afterReprice, canPrint } from "../components/labels-model";

describe("a failed re-pricing never leaves a selection the labels do not match (R2-3)", () => {
  const was = { listId: "retail", branchId: "khartoum" };
  const want = { listId: "wholesale", branchId: "khartoum" };
  it("success: the requested list and branch become both the selection and the priced-for pair", () => {
    expect(afterReprice(was, want, true)).toEqual({ selected: want, pricedFor: want });
  });
  it("failure: the selection reverts to the last successfully priced pair", () => {
    expect(afterReprice(was, want, false)).toEqual({ selected: was, pricedFor: was });
  });
  it("printing is off while busy, with nothing to print, or when the prices are not for the selection shown", () => {
    expect(canPrint({ total: 3, busy: false, selected: was, pricedFor: was })).toBe(true);
    expect(canPrint({ total: 3, busy: true, selected: was, pricedFor: was })).toBe(false);
    expect(canPrint({ total: 0, busy: false, selected: was, pricedFor: was })).toBe(false);
    expect(canPrint({ total: 3, busy: false, selected: want, pricedFor: was })).toBe(false);
  });
});

describe("numbers typed in the label screen (R41a: a comma, a loose ٬ and stray characters are refused, never guessed)", () => {
  it.each([
    ["1,500", 0],
    ["1,000", 0], // must not become 1
    ["1,5", 0],
    ["١٬٥٠٠", 1000], // strict 3-digit groups: 1500, capped at one print
    ["١٬٠٠٠", 1000],
    ["٢٬٥", 0], // R41a: not a 3-digit group, refused
    ["1.5.2", 0],
    ["1e3", 0],
    ["٣٫٥", 0], // a fraction of a label is refused
    ["2.9", 0],
    ["٣", 3],
    ["۱۲", 12],
  ])("parseCount(%j) = %i", (text, n) => {
    expect(parseCount(text)).toBe(n);
  });
  it.each([
    ["-1.5", "-1.5"],
    ["٣٫٥", "3.5"],
    ["−2", "-2"],
    ["1,5", "1,5"], // kept as typed so the field can show the error; never turned into 1.5
    ["٢٬٥", "2٬5"], // kept, so the field can refuse it (R41a)
    ["−1.2.3", "-1.2.3"],
  ])("normalizeSigned(%j) = %j", (text, out) => {
    expect(normalizeSigned(text)).toBe(out);
  });
});
