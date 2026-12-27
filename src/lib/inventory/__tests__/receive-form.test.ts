import { describe, expect, it } from "vitest";
import type { ReceiptLine, ReceiptLoad } from "@/types/receipt";
import { choose, hasRest, openForm, reread, setParts } from "../receive-form";
import { receiptParts } from "../receipts";

const line = (id: string, left: number, ordered = 10): ReceiptLine => ({ invoiceLineId: id, lineNo: 1, itemId: `i-${id}`, code: id, nameAr: id, nameEn: null, unitId: "pc", units: [{ unitId: "pc", nameAr: "حبة", nameEn: null, factor: "1", allowsFractions: false }],
  ordered: String(ordered), received: String(ordered - left), short: "0", remaining: String(left), remainingBase: String(left), trackBatches: false });
/** what is left, by warehouse and line; a warehouse or a line that is done is not in the answer */
const load = (left: Record<string, Record<string, number>>): ReceiptLoad => ({ invoiceId: "v", number: "PUR-1", status: "posted", receiptMode: "later", invoiceDate: "2027-01-01", expectedDate: null, supplier: "م", branchId: "b",
  warehouses: Object.entries(left).map(([id, ls]) => ({ warehouseId: id, nameAr: id, nameEn: null, earliestDate: "2027-01-01", lines: Object.entries(ls).map(([l, n]) => line(l, n)) })) });
const typed = (f: ReturnType<typeof openForm>, w: string) => Object.fromEntries(Object.entries(f.opened[w]?.parts ?? {}).map(([l, p]) => [l, p.map((x) => x.qty)]));

describe("which warehouse the form is on", () => {
  it("the one the address names, else the only one; with several nobody chose, so none is open and nothing is filled in", () => {
    expect(openForm(load({ W: { a: 10 }, W2: { b: 7 } }), "W2")).toMatchObject({ chosen: "W2", opened: { W2: {} } });
    expect(openForm(load({ W: { a: 10 } }), null).chosen).toBe("W");
    expect(openForm(load({ W: { a: 10 }, W2: { b: 7 } }), null)).toEqual({ chosen: null, opened: {} });
  });
  it("one the address names that has nothing left is still the one: another is not opened in its place", () => {
    expect(openForm(load({ W2: { b: 7 } }), "W")).toEqual({ chosen: "W", opened: {} });
  });
  it("no read of the page moves it, or fills in a quantity for another, when a colleague received all of it", () => {
    const f = reread(openForm(load({ W: { a: 10 }, W2: { b: 7 } }), "W"), load({ W2: { b: 7 } }));
    expect(f.chosen).toBe("W");
    expect(Object.keys(f.opened)).toEqual(["W"]);
    expect(hasRest(f.opened.W)).toBe(false);
  });
  it("the person chooses another: only then are its quantities filled in; the first comes back as it was left", () => {
    const l = load({ W: { a: 10 }, W2: { b: 7 } });
    let f = setParts(openForm(l, "W"), "W", "a", (p) => [{ ...p[0], qty: "4" }]);
    f = choose(f, l, "W2");
    expect([f.chosen, typed(f, "W2")]).toEqual(["W2", { b: ["7"] }]);
    expect(typed(choose(f, l, "W"), "W")).toEqual({ a: ["4"] });
  });
});

describe("another read of the page", () => {
  it("lowers what is left, and leaves every quantity on the screen, typed or filled in; one above what is left is marked", () => {
    let f = setParts(openForm(load({ W: { a: 10, c: 8 } }), "W"), "W", "a", (p) => [{ ...p[0], qty: "4" }]);
    f = reread(f, load({ W: { a: 6, c: 5 } }));
    expect(f.opened.W.lines.map((l) => [l.remaining, l.received])).toEqual([["6", "4"], ["5", "5"]]);
    expect(typed(f, "W")).toEqual({ a: ["4"], c: ["8"] });
    expect(f.opened.W.lines.map((l) => receiptParts(l, f.opened.W.parts[l.invoiceLineId]))).toEqual([[{ invoiceLineId: "a", unitId: "pc", qty: "4" }], "over"]);
  });
  it("never raises what is left, nor a quantity, though a note was cancelled meanwhile; and what it lowered stays lowered", () => {
    const f = reread(reread(openForm(load({ W: { a: 6 } }), "W"), load({ W: { a: 2 } })), load({ W: { a: 10 } }));
    expect([f.opened.W.lines[0].remaining, typed(f, "W")]).toEqual(["2", { a: ["6"] }]);
  });
  it("a line that is done stays on the screen with nothing left, so what a refusal said of it does not disappear", () => {
    const f = reread(openForm(load({ W: { a: 10, c: 8 } }), "W"), load({ W: { c: 8 } }));
    expect(f.opened.W.lines.map((l) => [l.invoiceLineId, l.received, l.remaining])).toEqual([["a", "10", "0"], ["c", "2", "8"]]);
    expect(hasRest(f.opened.W)).toBe(true);
  });
  it("adds no line and no warehouse", () => {
    const f = reread(openForm(load({ W: { a: 10 } }), "W"), load({ W: { a: 10, z: 3 }, W3: { y: 1 } }));
    expect([f.opened.W.lines.length, Object.keys(f.opened)]).toEqual([1, ["W"]]);
  });
});
