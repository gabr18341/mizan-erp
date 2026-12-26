import { describe, expect, it } from "vitest";
import { compareDecimal } from "@/lib/money/decimal-sum";
import {
  baseQtyIssue, countChunks, countKey, countProgress, countRequestIds, linePayloads, openingClientErrors, openingRowsPayload, postPath, qtyDecimalsFor, receivePlan, reversePath,
  shortagePath, statusTone, writeOffContext,
} from "../components/stock/stock-model";

describe("compareDecimal (exact, no floats)", () => {
  it("compares plain decimals", () => {
    expect(compareDecimal("10", "9.999999")).toBe(1);
    expect(compareDecimal("0.1", "0.10")).toBe(0);
    expect(compareDecimal("2", "12")).toBe(-1);
    expect(compareDecimal("1,5", "1")).toBeNull();
  });
});

describe("statusTone: one badge colour family per state (the word always shown with it)", () => {
  it.each([
    ["transfer", "draft", "draft"], ["transfer", "sent", "neutral"], ["transfer", "received", "posted"], ["transfer", "cancelled", "cancelled"],
    ["count", "in_progress", "draft"], ["count", "submitted", "neutral"], ["count", "posted", "posted"],
    ["writeOff", "posted", "posted"], ["writeOff", "reversed", "cancelled"], ["opening", "undone", "cancelled"],
  ] as const)("%s %s -> %s", (kind, status, tone) => {
    expect(statusTone(kind, status)).toBe(tone);
  });
});

describe("qtyDecimalsFor (O22 replaces the interim R47 cap where the unit is known)", () => {
  it("a weighed item takes 3 places in its base unit; other units follow their flag", () => {
    expect(qtyDecimalsFor({ isWeighed: true, baseUnitId: "kg" }, "kg", { kg: false })).toBe(3);
    expect(qtyDecimalsFor({ isWeighed: false, baseUnitId: "p" }, "p", { p: false })).toBe(0);
  });
});

describe("receivePlan: the receiver confirms EVERY line in one final receipt", () => {
  const lines = [{ lineId: "l1", sent: "24", decimals: 6 }, { lineId: "l2", sent: "10", decimals: 6 }];
  it("all confirmed as sent: no shortage, payload has every line", () => {
    const p = receivePlan(lines, { l1: { text: "24", note: "" }, l2: { text: "10", note: "" } });
    expect(p).toEqual({ ok: true, lines: [{ lineId: "l1", qtyReceived: "24" }, { lineId: "l2", qtyReceived: "10" }], short: [], problems: {} });
  });
  it("a line left empty is not confirmed: nothing is sent", () => {
    const p = receivePlan(lines, { l1: { text: "24", note: "" }, l2: { text: "", note: "" } });
    expect(p).toMatchObject({ ok: false, problems: { l2: "missing" } });
  });
  it("a short line needs a note and is listed as shortage; zero received is a full shortage", () => {
    expect(receivePlan(lines, { l1: { text: "20", note: "" }, l2: { text: "0", note: "" } }))
      .toMatchObject({ ok: false, problems: { l1: "noteRequired", l2: "noteRequired" }, short: ["l1", "l2"] });
    const p = receivePlan(lines, { l1: { text: "20", note: "تالفة" }, l2: { text: "10", note: "" } });
    expect(p).toEqual({ ok: true, lines: [{ lineId: "l1", qtyReceived: "20", note: "تالفة" }, { lineId: "l2", qtyReceived: "10" }], short: ["l1"], problems: {} });
  });
  it("more than sent is refused (exceeds_sent), a comma is refused (R41a)", () => {
    expect(receivePlan(lines, { l1: { text: "25", note: "" }, l2: { text: "1,0", note: "" } })).toMatchObject({ ok: false, problems: { l1: "exceeds", l2: "comma" } });
  });
});

describe("who approves", () => {
  const me = { userId: "u1", memberId: "m1", role: "branch_manager" };
  it("write-off post: the owner and a non-maker approver post from their own session; a maker asks for a PIN", () => {
    expect(postPath({ ...me, role: "owner" }, { makers: ["u1"] }, false)).toBe("self");
    expect(postPath(me, { makers: ["u2"] }, true)).toBe("self");
    expect(postPath(me, { makers: ["u1"] }, true)).toBe("approval");
    expect(postPath(me, { makers: [] }, false)).toBe("approval");
  });
  it("reversal: anyone who took part in the original (maker, poster, approver) asks for a PIN, except the owner", () => {
    const doc = { makers: ["u2"], postedBy: "u3", approvedBy: "m9" };
    expect(reversePath(me, doc, true)).toBe("self");
    expect(reversePath(me, { ...doc, postedBy: "u1" }, true)).toBe("approval");
    expect(reversePath(me, { ...doc, approvedBy: "m1" }, true)).toBe("approval");
    expect(reversePath({ ...me, role: "owner" }, { ...doc, makers: ["u1"] }, false)).toBe("self");
  });
  it("transfer shortage: the owner approves it himself; anyone else needs an approver over the SOURCE branch", () => {
    expect(shortagePath({ ...me, role: "owner" })).toBe("self");
    expect(shortagePath(me)).toBe("approval");
  });
  it("the write-off token is bound to the version shown (post-v<n>) or to the reversal", () => {
    expect(writeOffContext("a1", { post: 3 })).toEqual({ type: "stock_write_off", id: "a1", reason: "post-v3" });
    expect(writeOffContext("a1", "reverse")).toEqual({ type: "stock_write_off", id: "a1", reason: "reverse" });
  });
});

describe("document lines (transfer, write-off)", () => {
  const base = { key: "k", itemId: "i1", unitId: "u1", qty: "12", batchId: "", trackBatches: false, decimals: 6, note: "", reason: "" };
  it("a valid line becomes the action's line; empty optional keys are left out", () => {
    expect(linePayloads([base])).toEqual({ ok: true, lines: [{ itemId: "i1", unitId: "u1", qty: "12" }], problems: {} });
  });
  it("problems per line: no item, no quantity, a comma, zero, a missing batch for a tracked item", () => {
    const r = linePayloads([
      { ...base, key: "a", itemId: "" },
      { ...base, key: "b", qty: "" },
      { ...base, key: "c", qty: "1,5" },
      { ...base, key: "d", qty: "0" },
      { ...base, key: "e", trackBatches: true },
    ]);
    expect(r).toMatchObject({ ok: false, problems: { a: "item", b: "qty", c: "comma", d: "qty", e: "batch" } });
  });
  it("too many decimals for a weighed item is refused", () => {
    expect(linePayloads([{ ...base, qty: "1.2345", decimals: 3 }])).toMatchObject({ ok: false, problems: { k: "decimals" } });
  });
});

describe("count entry", () => {
  it("keys are item + batch", () => {
    expect(countKey("i", null)).toBe("i:");
    expect(countKey("i", "b")).toBe("i:b");
  });
  it("typed, valid entries are sent, at most 500 per call; a number typed again is sent though it equals the saved one (T014: the line takes the new moment)", () => {
    const entries: Record<string, { itemId: string; batchId: string | null; text: string; saved: string | null }> = {};
    for (let i = 0; i < 1203; i++) entries[`i${i}:`] = { itemId: `i${i}`, batchId: null, text: String(i), saved: null };
    entries["same:"] = { itemId: "same", batchId: null, text: "5", saved: "5" };
    entries["blank:"] = { itemId: "blank", batchId: null, text: "", saved: null };
    const { chunks, problems } = countChunks(entries, () => 6);
    expect(chunks.map((c) => c.length)).toEqual([500, 500, 204]);
    expect(chunks[2].at(-1)).toEqual({ itemId: "same", countedQty: "5" });
    expect(chunks[0][0]).toEqual({ itemId: "i0", countedQty: "0" });
    expect(problems).toEqual({});
  });
  it("a malformed entry is a problem of that entry, and nothing of it is sent", () => {
    const { chunks, problems } = countChunks({ "a:": { itemId: "a", batchId: null, text: "1,5", saved: null }, "b:b1": { itemId: "b", batchId: "b1", text: "2", saved: null } }, () => 6);
    expect(problems).toEqual({ "a:": "comma" });
    expect(chunks).toEqual([[{ itemId: "b", batchId: "b1", countedQty: "2" }]]);
  });
  it("request ids: 98, 97, then 98 are three saves; only a repeat after a lost answer keeps its id (T014)", () => {
    let n = 0;
    const ids = countRequestIds(() => `r${++n}`);
    const of = (q: string) => [{ itemId: "i", countedQty: q }];
    expect(ids.of(of("98"))).toBe("r1");
    expect(ids.of(of("98"))).toBe("r1"); // no answer came: the same call again
    ids.answered(of("98"));
    expect(ids.of(of("97"))).toBe("r2"); ids.answered(of("97"));
    expect(ids.of(of("98"))).toBe("r3");
    // the answer of 98 was lost and the line was typed again: a new save, whatever was typed; other lines keep theirs
    expect(ids.of([{ itemId: "j", batchId: "b", countedQty: "1" }])).toBe("r4");
    ids.typed("i:");
    expect(ids.of(of("98"))).toBe("r5");
    expect(ids.of([{ itemId: "j", batchId: "b", countedQty: "1" }])).toBe("r4");
  });
  it("progress counts lines counted (zero counts) out of all", () => {
    expect(countProgress([{ countedQty: "0" }, { countedQty: null }, { countedQty: "3" }])).toEqual({ counted: 2, total: 3 });
  });
});

describe("opening stock rows", () => {
  const row = { key: "r", warehouseCode: "MAIN", itemCode: "SUG1", unit: "حبة", qty: "10", unitCost: "1180.5", batchNo: "", expiryDate: "" };
  it("map to the RPC's keys; empty optional cells are left out", () => {
    expect(openingRowsPayload([row])).toEqual([{ warehouse_code: "MAIN", item_code: "SUG1", unit: "حبة", qty: "10", unit_cost: "1180.5" }]);
    expect(openingRowsPayload([{ ...row, batchNo: "B-7", expiryDate: "2027-06-30" }])[0]).toMatchObject({ batch_no: "B-7", expiry_date: "2027-06-30" });
  });
  it("client checks before the server: required cells, quantity > 0, cost >= 0, both read by R41a", () => {
    expect(openingClientErrors([row])).toEqual({});
    expect(openingClientErrors([{ ...row, itemCode: "", qty: "0", unitCost: "1,5" }])).toEqual({ "1.item": "required", "1.qty": "invalid", "1.unit_cost": "comma" });
    expect(openingClientErrors([{ ...row, unitCost: "0" }])).toEqual({});
  });
});

describe("baseQtyIssue (R54): a whole-only base takes only whole base quantities, the client mirror of fraction_base_qty", () => {
  const piece = { isWeighed: false, baseUnitId: "p" };
  const fr = { p: false, kg: true, g: true, c: false };
  it("0.5 kilo of a piece-based item is half a piece: the base quantity is named", () => {
    expect(baseQtyIssue(piece, "kg", "1", "0.5", fr)).toEqual({ baseQty: "0.5" });
    expect(baseQtyIssue(piece, "kg", "1", "2", fr)).toBeNull();
    expect(baseQtyIssue(piece, "c", "24", "0.25", { ...fr, c: true })).toBeNull();          // 6 pieces
    expect(baseQtyIssue(piece, "c", "24", "0.3", { ...fr, c: true })).toEqual({ baseQty: "7.2" });
  });
  it("nothing in the base unit itself (O22 decides there), nothing when the base allows fractions, nothing for text that is not a number", () => {
    expect(baseQtyIssue(piece, "p", "1", "0.5", fr)).toBeNull();
    expect(baseQtyIssue({ isWeighed: false, baseUnitId: "kg" }, "g", "0.001", "12.5", fr)).toBeNull();
    expect(baseQtyIssue(piece, "kg", "1", "1.2.3", fr)).toBeNull();
    expect(baseQtyIssue(piece, "kg", "1", "", fr)).toBeNull();
    expect(baseQtyIssue(piece, "kg", undefined, "0.5", fr)).toBeNull();   // factor unknown: the server decides
    expect(baseQtyIssue({ isWeighed: false, baseUnitId: "x" }, "kg", "1", "0.5", fr)).toBeNull(); // base flag unknown
  });
  it("a weighed item takes 3 decimals in its whole-only base, not 4", () => {
    const w = { isWeighed: true, baseUnitId: "p" };
    expect(baseQtyIssue(w, "kg", "1", "0.125", fr)).toBeNull();
    expect(baseQtyIssue(w, "kg", "1", "0.1255", fr)).toEqual({ baseQty: "0.1255" });
  });
});
