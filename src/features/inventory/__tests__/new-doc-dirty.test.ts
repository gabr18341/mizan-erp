import { describe, expect, it } from "vitest";
import { hasEdits } from "@/components/ui/leave-guard-model";
import { docSignature, transferHead } from "../components/stock/stock-model";
import type { LineDraft } from "../components/stock/stock-model";
import { voucherSignature } from "../components/stock/voucher-model";

// A NEW stock document warns on leaving once anything differs from the blank form (I3, new documents), and not before.
const TODAY = "2026-12-10";
const line = (qty: string, extra: Partial<LineDraft> = {}): LineDraft =>
  ({ key: "k1", itemId: "i1", unitId: "u1", qty, batchId: "", trackBatches: false, decimals: 3, note: "", reason: "", ...extra });
const branchOf = (id: string) => (id ? "b1" : undefined);
const blankTransfer = { sourceWarehouseId: "", destWarehouseId: "", staged: false, note: "", docDate: "" };
const sigT = (x: typeof blankTransfer, lines: LineDraft[]) => docSignature(transferHead(x, branchOf, TODAY), lines);

describe("hasEdits", () => {
  it("is true only while the signatures differ and no save is under way", () => {
    expect(hasEdits("a", "a", false)).toBe(false);
    expect(hasEdits("b", "a", false)).toBe(true);
    expect(hasEdits("b", "a", true)).toBe(false);
  });
});

describe("a new transfer", () => {
  const saved = sigT(blankTransfer, []);
  it("untouched: no edits (the date field filling itself with today is not one)", () => {
    expect(hasEdits(sigT({ ...blankTransfer, docDate: TODAY }, []), saved, false)).toBe(false);
  });
  it("a line, a warehouse, a note or another day is an edit; blank spaces in the note are not", () => {
    expect(hasEdits(sigT(blankTransfer, [line("1")]), saved, false)).toBe(true);
    expect(hasEdits(sigT({ ...blankTransfer, sourceWarehouseId: "w1" }, []), saved, false)).toBe(true);
    expect(hasEdits(sigT({ ...blankTransfer, note: "x" }, []), saved, false)).toBe(true);
    expect(hasEdits(sigT({ ...blankTransfer, docDate: "2026-11-26" }, []), saved, false)).toBe(true);
    expect(hasEdits(sigT({ ...blankTransfer, note: "   " }, []), saved, false)).toBe(false);
  });
  it("an edit undone is no edit", () => {
    expect(hasEdits(sigT(blankTransfer, []), saved, false)).toBe(false);
  });
});

describe("a new voucher", () => {
  const o = { direction: "issue" as const, costVisible: false, today: TODAY };
  const blank = { warehouseId: "", reasonId: "", note: "", docDate: "" };
  const saved = voucherSignature(blank, [], o);
  it("untouched = no edits; a line or a reason = edits", () => {
    expect(hasEdits(voucherSignature({ ...blank, docDate: TODAY }, [], o), saved, false)).toBe(false);
    expect(hasEdits(voucherSignature(blank, [line("2")], o), saved, false)).toBe(true);
    expect(hasEdits(voucherSignature({ ...blank, reasonId: "r1" }, [], o), saved, false)).toBe(true);
  });
});
