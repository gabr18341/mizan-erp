import { describe, expect, it } from "vitest";
import { fail, ok } from "@/lib/actions/result";
import type { ReceiptLine, ReceiptLoad } from "@/types/receipt";
import { choose, hasRest, judges, openForm, reread, setParts } from "../receive-form";
import { restored } from "../kept-receipt";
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
  it("follows what is left down, and leaves every quantity on the screen, typed or filled in; one above what is left is marked", () => {
    let f = setParts(openForm(load({ W: { a: 10, c: 8 } }), "W"), "W", "a", (p) => [{ ...p[0], qty: "4" }]);
    f = reread(f, load({ W: { a: 6, c: 5 } }));
    expect(f.opened.W.lines.map((l) => [l.remaining, l.received])).toEqual([["6", "4"], ["5", "5"]]);
    expect(typed(f, "W")).toEqual({ a: ["4"], c: ["8"] });
    expect(f.opened.W.lines.map((l) => receiptParts(l, f.opened.W.parts[l.invoiceLineId]))).toEqual([[{ invoiceLineId: "a", unitId: "pc", qty: "4" }], "over"]);
  });
  it("what is left follows the server up as well, when a colleague cancelled a note; no quantity on the screen changes", () => {
    const taken = reread(openForm(load({ W: { a: 6 } }), "W"), load({}));
    expect(hasRest(taken.opened.W)).toBe(false);
    const f = reread(taken, load({ W: { a: 10 } }));
    expect([f.opened.W.lines[0].remaining, f.opened.W.lines[0].received, typed(f, "W")]).toEqual(["10", "0", { a: ["6"] }]);
    expect(hasRest(f.opened.W)).toBe(true);
    const cleared = reread(setParts(taken, "W", "a", (ps) => [{ ...ps[0], qty: "" }]), load({ W: { a: 10 } }));
    expect(typed(cleared, "W")).toEqual({ a: [""] });
  });
  it("a line that is done stays on the screen with nothing left, so what a refusal said of it does not disappear", () => {
    const f = reread(openForm(load({ W: { a: 10, c: 8 } }), "W"), load({ W: { c: 8 } }));
    expect(f.opened.W.lines.map((l) => [l.invoiceLineId, l.received, l.remaining])).toEqual([["a", "10", "0"], ["c", "2", "8"]]);
    expect(hasRest(f.opened.W)).toBe(true);
  });
  it("a line that has something left again, though it had nothing when the warehouse was opened, comes with an empty quantity; no other warehouse is opened", () => {
    const f = reread(openForm(load({ W: { a: 10 } }), "W"), load({ W: { a: 10, z: 3 }, W3: { y: 1 } }));
    expect([typed(f, "W"), Object.keys(f.opened)]).toEqual([{ a: ["10"], z: [""] }, ["W"]]);
  });
  it("the warehouse the form is on had nothing left, and has again: its lines come, every quantity empty", () => {
    const f = reread(openForm(load({ W2: { b: 7 } }), "W"), load({ W: { a: 10 }, W2: { b: 7 } }));
    expect([f.chosen, Object.keys(f.opened), typed(f, "W")]).toEqual(["W", ["W"], { a: [""] }]);
    expect(hasRest(f.opened.W)).toBe(true);
  });
});

describe("which answer judges the request that was sent", () => {
  it("a success, and a refusal of what it asks for", () => {
    expect(judges(ok({}))).toBe(true);
    for (const code of ["VALIDATION_FAILED", "NOT_FOUND", "PERIOD_CLOSED", "BATCH_REQUIRED", "DUPLICATE", "IN_USE"] as const) expect(judges(fail(code))).toBe(true);
  });
  it("not one given before the server looked for the note an earlier press made: it may be there", () => {
    for (const code of ["NOT_AUTHENTICATED", "MFA_REQUIRED", "RATE_LIMITED", "UNKNOWN", "NOT_A_MEMBER", "INSUFFICIENT_PERMISSION", "BRANCH_OUT_OF_SCOPE", "SUBSCRIPTION_READ_ONLY"] as const) expect(judges(fail(code))).toBe(false);
  });
});

describe("a request kept from before the page was drawn again", () => {
  const body = (lines: [string, string][], warehouseId = "W") => ({ companyId: "c", requestId: "r", invoiceId: "v", warehouseId, lines: lines.map(([invoiceLineId, qty]) => ({ invoiceLineId, unitId: "pc", qty })) });
  const gone = { nameAr: "استُلم كله", nameEn: "All received" };
  it("the form shows its quantities, not what is left now; a line it did not name is empty", () => {
    const f = restored(load({ W: { a: 6, c: 8 }, W2: { b: 7 } }), body([["a", "4"]]), gone)!;
    expect([f.chosen, Object.keys(f.opened), typed(f, "W")]).toEqual(["W", ["W"], { a: ["4"], c: [""] }]);
    expect(f.opened.W.lines[0].remaining).toBe("6");
  });
  it("two units or batches of a line are two parts of it", () => {
    expect(typed(restored(load({ W: { a: 6 } }), body([["a", "4"], ["a", "1"]]), gone)!, "W")).toEqual({ a: ["4", "1"] });
  });
  it("a line, or the whole warehouse, that the server no longer names stands with its quantity until the request is judged and the page read again; then it leaves", () => {
    const f = restored(load({ W: { c: 8 } }), body([["a", "10"]]), gone)!;
    expect([typed(f, "W"), f.opened.W.lines.map((l) => l.nameAr)]).toEqual([{ c: [""], a: ["10"] }, ["c", "استُلم كله"]]);
    expect(reread(f, load({ W: { c: 8 } })).opened.W.lines.map((l) => l.invoiceLineId)).toEqual(["c"]);
    // the note was cancelled since: the line is there again, as itself
    expect(reread(f, load({ W: { c: 8, a: 10 } })).opened.W.lines.map((l) => [l.invoiceLineId, l.nameAr, l.remaining])).toEqual([["c", "c", "8"], ["a", "a", "10"]]);
    expect(typed(reread(f, load({ W: { c: 8, a: 10 } })), "W")).toEqual({ c: [""], a: [""] });
    const all = restored(load({ W2: { b: 7 } }), body([["a", "10"]]), gone)!;
    expect([all.chosen, typed(all, "W")]).toEqual(["W", { a: ["10"] }]);
    expect(reread(all, load({ W2: { b: 7 } }))).toEqual({ chosen: "W", opened: {} });
  });
  it("one that surely recorded nothing is only what was typed: lines that are done are left out, and nothing comes back when none is left", () => {
    expect(typed(restored(load({ W: { c: 8 } }), body([["a", "10"], ["c", "3"]]), null)!, "W")).toEqual({ c: ["3"] });
    expect(restored(load({ W2: { b: 7 } }), body([["a", "10"]]), null)).toBeNull();
  });
});
