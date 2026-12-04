import { describe, expect, it } from "vitest";
import { approvalRefusal, docSignature } from "../components/stock/stock-model";
import { buildOpeningTemplateCsv, openingTableToRows } from "../components/stock/opening-import";

const line = (o: Partial<{ key: string; itemId: string; unitId: string; qty: string; batchId: string; note: string; reason: string }> = {}) => ({
  key: "k", itemId: "i1", unitId: "u1", qty: "10", batchId: "", trackBatches: false, decimals: 3, note: "", reason: "", ...o,
});

describe("docSignature: what a draft holds, to know whether the screen shows unsaved edits (I-1)", () => {
  it("is equal for the same content however it was typed (Arabic digits, trailing zeros, line keys, spaces in notes)", () => {
    expect(docSignature({ w: "a", note: " x " }, [line({ qty: "10" })])).toBe(docSignature({ w: "a", note: "x" }, [line({ key: "other", qty: "١٠.0" })]));
  });
  it("differs when a quantity, a unit, a batch, a line reason, a line, or a head field changes", () => {
    const base = docSignature({ w: "a", note: "" }, [line()]);
    for (const changed of [
      docSignature({ w: "a", note: "" }, [line({ qty: "5" })]), docSignature({ w: "a", note: "" }, [line({ unitId: "u2" })]),
      docSignature({ w: "a", note: "" }, [line({ batchId: "b" })]), docSignature({ w: "a", note: "" }, [line({ reason: "lost" })]),
      docSignature({ w: "a", note: "" }, [line(), line({ key: "k2", itemId: "i2" })]), docSignature({ w: "b", note: "" }, [line()]),
    ]) expect(changed).not.toBe(base);
  });
  it("an unreadable quantity still counts as a change (never equal to the saved figure)", () => {
    expect(docSignature({}, [line({ qty: "1,0" })])).not.toBe(docSignature({}, [line({ qty: "10" })]));
  });
});

describe("approvalRefusal: each refusal its own sentence (I-7)", () => {
  it("at the PIN step a refusal is a wrong PIN, or a lock with its time", () => {
    expect(approvalRefusal({ ok: false, code: "INVALID_APPROVER" }, "pin")).toBe("wrongPin");
    expect(approvalRefusal({ ok: false, code: "INVALID_APPROVER", detail: { locked_until: "x" } }, "pin")).toBe("locked");
  });
  it("after a token: took part in the document, does not cover the branch, or the approval expired/was used", () => {
    expect(approvalRefusal({ ok: false, code: "APPROVAL_REQUIRED" }, "token")).toBe("notAllowed");
    expect(approvalRefusal({ ok: false, code: "INVALID_APPROVER", detail: { reason: "approver_branch" } }, "token")).toBe("approverBranch");
    expect(approvalRefusal({ ok: false, code: "INVALID_APPROVER" }, "token")).toBe("expired");
    expect(approvalRefusal({ ok: false, code: "RATE_LIMITED" }, "token")).toBeNull();
  });
});

describe("opening stock from a file (R45)", () => {
  it("reads Arabic or English headers into the grid's rows, with the file line of each", () => {
    const r = openingTableToRows([
      ["رمز المخزن", "رمز الصنف", "الوحدة", "الكمية", "تكلفة الوحدة", "رقم التشغيلة", "تاريخ الانتهاء"],
      ["MAIN", "SUG1", "كرتونة", 10, "26500", "", ""],
      [],
      ["MAIN", "MLK1", "حبة", "60", 1850, "LB-2611", "31/03/2027"],
    ]);
    expect(r.problems).toEqual([]);
    expect(r.lines).toEqual([2, 4]);
    expect(r.rows.map((x) => ({ ...x, key: undefined }))).toEqual([
      { key: undefined, warehouseCode: "MAIN", itemCode: "SUG1", unit: "كرتونة", qty: "10", unitCost: "26500", batchNo: "", expiryDate: "" },
      { key: undefined, warehouseCode: "MAIN", itemCode: "MLK1", unit: "حبة", qty: "60", unitCost: "1850", batchNo: "LB-2611", expiryDate: "2027-03-31" },
    ]);
    expect(openingTableToRows([["warehouse_code", "item_code", "unit", "qty", "unit_cost"], ["KH", "A", "Piece", "1", "0"]]).rows[0]).toMatchObject({ warehouseCode: "KH", unitCost: "0" });
  });
  it("names missing, unknown and duplicate columns, and refuses more than 1000 rows before anything is sent", () => {
    const r = openingTableToRows([["رمز المخزن", "الكمية", "لون", "الكمية"], ["A", "1", "x", "2"]]);
    expect(r.problems).toEqual(expect.arrayContaining([
      { code: "unknown_column", column: "لون" }, { code: "duplicate_column", column: "qty" },
      { code: "missing_column", column: "item_code" }, { code: "missing_column", column: "unit" }, { code: "missing_column", column: "unit_cost" },
    ]));
    const many = [["warehouse_code", "item_code", "unit", "qty", "unit_cost"], ...Array.from({ length: 1001 }, () => ["W", "A", "u", "1", "1"])];
    expect(openingTableToRows(many).problems).toContainEqual({ code: "too_many_rows", max: 1000 });
  });
  it("a date the file gives as a date cell or ISO is kept; anything else is kept as typed so the server names it", () => {
    const head = ["warehouse_code", "item_code", "unit", "qty", "unit_cost", "expiry_date"];
    expect(openingTableToRows([head, ["W", "A", "u", "1", "1", new Date("2027-01-31T00:00:00Z")]]).rows[0].expiryDate).toBe("2027-01-31");
    expect(openingTableToRows([head, ["W", "A", "u", "1", "1", "2027-02-28"]]).rows[0].expiryDate).toBe("2027-02-28");
    expect(openingTableToRows([head, ["W", "A", "u", "1", "1", "قريباً"]]).rows[0].expiryDate).toBe("قريباً");
  });
  it("the template is UTF-8 with a BOM and the Arabic headers", () => {
    const csv = buildOpeningTemplateCsv("ar");
    expect(csv.charCodeAt(0)).toBe(0xfeff);
    expect(csv.split("\r\n")[0]).toBe("﻿رمز المخزن,رمز الصنف,الوحدة,الكمية,تكلفة الوحدة,رقم التشغيلة,تاريخ الانتهاء");
  });
});

describe("stock lists read the latest documents only, and say so when the page is full (minor: capped lists)", async () => {
  const { readFileSync } = await import("node:fs");
  const { STOCK_LIST_CAP, listIsCapped } = await import("../components/stock/stock-model");
  it("a list holding the cap is marked as cut; a shorter one is not", () => {
    expect(STOCK_LIST_CAP).toBe(100);
    expect(listIsCapped(100)).toBe(true);
    expect(listIsCapped(99)).toBe(false);
    expect(listIsCapped(50, 50)).toBe(true);
  });
  it.each(["transfers", "counts", "write-offs"])("the %s page reads with the shared cap (no literal limit)", (page) => {
    const src = readFileSync(`src/app/(app)/[companyId]/inventory/${page}/page.tsx`, "utf8");
    expect(src).toMatch(/STOCK_LIST_CAP/);
    expect(src).not.toMatch(/limit: \d/);
  });
  it.each(["views-transfers", "views-counts", "views-writeoffs", "views-opening"])("%s shows the note when the list is cut", (view) => {
    const src = readFileSync(`src/features/inventory/components/stock/${view}.tsx`, "utf8");
    expect(src).toMatch(/listIsCapped\(/);
    expect(src).toMatch(/"latestOnly"/);
  });
});

describe("after a count save, only what was sent and acknowledged is cleared (N-2)", async () => {
  const { keepUnsent } = await import("../components/stock/stock-model");
  it("keeps a line typed while the save was in flight, and a line edited again since it was sent", () => {
    expect(keepUnsent({ a: "5", b: "3", c: "7" }, { a: "5", c: "6" })).toEqual({ b: "3", c: "7" });
    expect(keepUnsent({}, { a: "5" })).toEqual({});
  });
});

describe("opening stock quantities keep 3 decimals at most, typed or from a file (N-3, R47)", async () => {
  const { openingClientErrors } = await import("../components/stock/stock-model");
  const { openingValidateSchema } = await import("../schemas");
  const row = { key: "k", warehouseCode: "MAIN", itemCode: "SUG1", unit: "حبة", qty: "1.2345", unitCost: "26500.123456", batchNo: "", expiryDate: "" };
  it("a typed row with 4 decimals is refused before the server; the cost keeps its 6", () => {
    expect(openingClientErrors([row])).toEqual({ "1.qty": "decimals" });
    expect(openingClientErrors([{ ...row, qty: "1.234" }])).toEqual({});
  });
  it("a file row goes through the same check", () => {
    const r = openingTableToRows([["warehouse_code", "item_code", "unit", "qty", "unit_cost"], ["MAIN", "SUG1", "حبة", "١٫٢٣٤٥", "10"]]);
    expect(openingClientErrors(r.rows)).toEqual({ "1.qty": "decimals" });
  });
  it("the input schema leaves numbers to the server (the service and the RPC name them per row)", () => {
    const base = { warehouse_code: "MAIN", item_code: "SUG1", unit: "حبة", unit_cost: "1" };
    const companyId = "11111111-1111-4111-8111-111111111111";
    expect(openingValidateSchema.safeParse({ companyId, rows: [{ ...base, qty: "1.2345" }] }).success).toBe(true);
  });
});

describe("round 2 minors", async () => {
  const m = await import("../components/stock/stock-model");
  it("m-f: a line reason equal to the document's is the same draft as «same as the document»", () => {
    const head = { w: "a", reason: "damaged", note: "" };
    expect(docSignature(head, [line({ reason: "damaged" })])).toBe(docSignature(head, [line({ reason: "" })]));
    expect(docSignature(head, [line({ reason: "expired" })])).not.toBe(docSignature(head, [line({ reason: "" })]));
  });
  it("m-j: a retried count step that had already happened says so, never «no balance changed»", () => {
    expect(m.countStepMessage("post", { alreadyDone: true })).toEqual({ key: "alreadyDone.post" });
    expect(m.countStepMessage("post", { adjusted: 2 })).toEqual({ key: "posted", values: { adjusted: 2 } });
    expect(m.countStepMessage("submit", { alreadyDone: true })).toEqual({ key: "alreadyDone.submit" });
    expect(m.countStepMessage("cancel", {})).toEqual({ key: "cancelled" });
  });
  it("m-l: a unit the page does not know keeps the one fallback of 3 decimals (O22 decides the rest)", () => {
    expect(m.qtyDecimalsFor({ isWeighed: false, baseUnitId: null }, "unknown", {})).toBe(3);
    expect(m.QTY_DECIMALS).toBe(3);
  });
});

describe("a draft re-read at a new version: unsaved edits that were dropped are named, our own save is not (I-A)", async () => {
  const { discardedEdits } = await import("../components/stock/DraftScope");
  it("names edits dropped by a save elsewhere, not a save of those very edits, and nothing without edits", () => {
    expect(discardedEdits({ version: "v1", current: "mine", saved: "old" }, "v2", "theirs")).toBe(true);
    expect(discardedEdits({ version: "v1", current: "mine", saved: "old" }, "v2", "mine")).toBe(false);
    expect(discardedEdits({ version: "v1", current: "old", saved: "old" }, "v2", "theirs")).toBe(false);
    expect(discardedEdits({ version: "v1", current: "mine", saved: "old" }, "v1", "old")).toBe(false);
    expect(discardedEdits(null, "v2", "theirs")).toBe(false);
  });
});

describe("my own save's confirmation lives outside the keyed editor and outlasts the re-read of what I saved (R3-1)", async () => {
  const { savedNoticeStays } = await import("../components/stock/DraftScope");
  it("stays when the new version holds what I showed (my save), ends when it holds something else (a save elsewhere)", () => {
    expect(savedNoticeStays({ version: "v1", current: "mine", saved: "old" }, "v2", "mine")).toBe(true);
    expect(savedNoticeStays({ version: "v1", current: "old", saved: "old" }, "v2", "theirs")).toBe(false);
    expect(savedNoticeStays({ version: "v1", current: "mine", saved: "old" }, "v2", "theirs")).toBe(false);
  });
  it("stays when the version did not move (a save that changed nothing) and on a first read", () => {
    expect(savedNoticeStays({ version: "v1", current: "old", saved: "old" }, "v1", "old")).toBe(true);
    expect(savedNoticeStays(null, "v1", "old")).toBe(true);
  });
});
