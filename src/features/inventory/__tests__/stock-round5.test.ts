import { describe, expect, it } from "vitest";
import { adjustmentSaveSchema, transferSaveSchema } from "../schemas";
import { plain } from "../repository";
import { docSignature, linePayloads, storedQty, transferHead, writeOffHead } from "../components/stock/stock-model";
import { toEditorLines } from "../components/stock/views-common";
import type { EditorLine } from "../components/stock/DocLinesEditor";
import type { DocNames } from "@/types/stock";

// I4-1: what the editor shows after its own save must sign the same as the re-read of what the save stored, or the confirmation
// is cleared and «أُهملت تعديلاتك غير المحفوظة» is shown right after a successful save.

const C = "11111111-1111-4111-8111-111111111111";
const D = "22222222-2222-4222-8222-222222222222";
const W1 = "33333333-3333-4333-8333-333333333331"; // branch A
const W2 = "33333333-3333-4333-8333-333333333332"; // branch A
const W3 = "33333333-3333-4333-8333-333333333333"; // branch B
const BRANCH: Record<string, string> = { [W1]: "A", [W2]: "A", [W3]: "B" };
const branchOf = (id: string) => BRANCH[id];
const I1 = "44444444-4444-4444-8444-444444444441";
const I2 = "44444444-4444-4444-8444-444444444442";
const U = "55555555-5555-4555-8555-555555555555";
const B = "66666666-6666-4666-8666-666666666666";
const names: DocNames = { items: {}, units: {}, batches: {}, warehouses: {}, people: {} } as unknown as DocNames;

const line = (o: Partial<EditorLine>): EditorLine => ({
  key: "k", itemId: I1, itemLabel: "", itemCode: "", unitId: U, units: [], qty: "1", batchId: "", trackBatches: false, batches: [], decimals: 3,
  note: "", reason: "", ...o,
}) as EditorLine;

/**
 * The server's documented normalisation, step by step (migrations 07 and 10, repository.ts):
 * - the action's schema trims notes (JS trim) and drops an empty one; the quantity is the parsed plain decimal;
 * - the RPC stores a note as nullif(btrim(note), ''); a quantity as numeric (no leading zeros, the scale as sent; migration 10 trim_scale);
 *   a line reason absent means the document's reason; a transfer's auto_receive = same branch and not staged (staged absent = false);
 * - the read gives plain(numeric) (no trailing zeros), note ?? "", batch ?? "", staged = !auto_receive, line reason folded by toEditorLines.
 */
const numericText = (v: string) => { const [w, f] = v.split("."); return (w.replace(/^0+(?=\d)/, "") || "0") + (f !== undefined ? "." + f : ""); };
const nullif = (s: string | undefined) => (s && s.trim() ? s.trim() : null);

type TransferValues = { sourceWarehouseId: string; destWarehouseId: string; staged: boolean; note: string; lines: EditorLine[] };
function transferRoundTrip(v: TransferValues): TransferValues {
  const p = linePayloads(v.lines);
  if (!p.ok) throw new Error("invalid lines");
  const sameBranch = branchOf(v.sourceWarehouseId) === branchOf(v.destWarehouseId);
  const input = transferSaveSchema.parse({ companyId: C, id: D, sourceWarehouseId: v.sourceWarehouseId, destWarehouseId: v.destWarehouseId, note: v.note,
    staged: sameBranch ? v.staged : undefined, lines: p.lines });
  const auto = sameBranch && !(input.staged ?? false);
  const stored = input.lines.map((l, i) => ({ id: `l${i}`, itemId: l.itemId, unitId: l.unitId, qty: plain(numericText(l.qty))!, batchId: l.batchId ?? null, note: nullif(l.note) }));
  return { sourceWarehouseId: v.sourceWarehouseId, destWarehouseId: v.destWarehouseId, staged: !auto, note: nullif(input.note) ?? "", lines: toEditorLines(stored, names, "ar", {}) };
}

type WriteOffValues = { warehouseId: string; reason: "expired" | "damaged" | "lost" | "other"; note: string; lines: EditorLine[] };
function writeOffRoundTrip(v: WriteOffValues): WriteOffValues {
  const p = linePayloads(v.lines);
  if (!p.ok) throw new Error("invalid lines");
  const input = adjustmentSaveSchema.parse({ companyId: C, id: D, warehouseId: v.warehouseId, reason: v.reason, note: v.note,
    lines: p.lines.map((l) => ({ ...l, reason: l.reason || undefined })) });
  const stored = input.lines.map((l, i) => ({ id: `l${i}`, itemId: l.itemId, unitId: l.unitId, qty: plain(numericText(l.qty))!, batchId: l.batchId ?? null,
    note: nullif(l.note), reason: l.reason ?? input.reason }));
  return { warehouseId: v.warehouseId, reason: input.reason, note: nullif(input.note) ?? "", lines: toEditorLines(stored, names, "ar", {}, input.reason) };
}

const tSig = (v: TransferValues) => docSignature(transferHead(v, branchOf), v.lines);
const wSig = (v: WriteOffValues) => docSignature(writeOffHead(v), v.lines);

describe("storedQty: a quantity as the server stores and reads it back (I4-1)", () => {
  it("drops leading zeros and trailing zeros, keeps 0 and 0.5", () => {
    expect(storedQty("06")).toBe("6");
    expect(storedQty("007.50")).toBe("7.5");
    expect(storedQty("00.5")).toBe("0.5");
    expect(storedQty(".5")).toBe("0.5");
    expect(storedQty("0")).toBe("0");
    expect(storedQty("6.")).toBe("6");
    expect(storedQty("١٬٥٠٠")).toBe("1500");
    expect(storedQty("٠٦")).toBe("6");
  });
  it("keeps an unreadable quantity apart (R41a refusals never equal a saved figure)", () => {
    expect(storedQty("1,5")).toBe("?1,5");
    expect(storedQty("1.2.3")).toBe("?1.2.3");
    expect(storedQty("٢٬٥")).toBe("?٢٬٥");
  });
});

describe("transferHead: staged as the server stores it (I4-1)", () => {
  it("a draft moved to another branch's warehouse reads back staged (auto_receive is false between branches)", () => {
    expect(transferHead({ sourceWarehouseId: W1, destWarehouseId: W3, staged: false, note: "" }, branchOf).staged).toBe(true);
    expect(transferHead({ sourceWarehouseId: W1, destWarehouseId: W2, staged: false, note: "" }, branchOf).staged).toBe(false);
    expect(transferHead({ sourceWarehouseId: W1, destWarehouseId: W2, staged: true, note: "" }, branchOf).staged).toBe(true);
  });
});

describe("the editor after its own save signs like the re-read of what the save stored, field by field (I4-1)", () => {
  const QTY = ["6", "06", "006.500", "6.", "6.000", ".5", "00.5", "0.250", "٦", "٠٦٫٥٠", "١٬٥٠٠", "10", "100", " 7 "];
  const NOTES = ["", " ", "  x  ", "\tملاحظة\n", "a  b", "ملاحظة"];
  const REASONS = ["", "expired", "lost", "other"] as const;
  const DESTS: [string, string][] = [[W1, W2], [W1, W3], [W3, W1]];

  it("transfers: every quantity, note, batch, staged and branch pairing", () => {
    let n = 0;
    for (const qty of QTY) for (const note of NOTES) for (const [src, dst] of DESTS) for (const staged of [false, true]) for (const batchId of ["", B]) {
      const v: TransferValues = { sourceWarehouseId: src, destWarehouseId: dst, staged, note, lines: [
        line({ key: "a", qty, note, batchId, trackBatches: !!batchId }), line({ key: "b", itemId: I2, qty: "3" }),
      ] };
      expect(tSig(transferRoundTrip(v)), JSON.stringify({ qty, note, src, dst, staged, batchId })).toBe(tSig(v));
      n++;
    }
    expect(n).toBe(QTY.length * NOTES.length * DESTS.length * 2 * 2);
  });

  it("write-offs: every quantity, note, line reason (none, the document's, another) and document reason", () => {
    for (const qty of QTY) for (const note of NOTES) for (const docReason of ["expired", "damaged"] as const) for (const lineReason of REASONS) {
      const v: WriteOffValues = { warehouseId: W1, reason: docReason, note: note || "x", lines: [
        line({ key: "a", qty, note, reason: lineReason }), line({ key: "b", itemId: I2, qty: "2", reason: docReason }),
      ] };
      expect(wSig(writeOffRoundTrip(v)), JSON.stringify({ qty, note, docReason, lineReason })).toBe(wSig(v));
    }
  });

  it("line order is kept, and a different stored content still differs (the rule is not made blind)", () => {
    const v: TransferValues = { sourceWarehouseId: W1, destWarehouseId: W2, staged: false, note: "", lines: [line({ key: "a", qty: "1" }), line({ key: "b", itemId: I2, qty: "2" })] };
    const swapped = { ...v, lines: [v.lines[1], v.lines[0]] };
    expect(tSig(swapped)).not.toBe(tSig(v));
    expect(tSig({ ...v, lines: [line({ key: "a", qty: "1.5" }), v.lines[1]] })).not.toBe(tSig(v));
    expect(tSig({ ...v, staged: true })).not.toBe(tSig(v));
    expect(tSig({ ...v, note: "y" })).not.toBe(tSig(v));
  });
});
