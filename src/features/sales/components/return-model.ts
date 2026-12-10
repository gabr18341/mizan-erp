import { sumDecimal } from "@/lib/money/decimal-sum";
import { parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";
import { parseAmountInput } from "@/lib/money/parse";
import type { InvoiceDetail } from "@/types/sales";

// The return form's arithmetic, pure (no decimal.js: the page budget). The server computes the exact refund (each line's share of the
// invoice's discounts and tax); this is what the form shows and sends, and the service sends the server's total once on a single
// refund's sum_mismatch.
type Line = InvoiceDetail["lines"][number];
const ZERO = BigInt(0);
const QTY_SCALE = 6;

/** A line's typed return: one quantity, or (a line sold from several batches, M-2) one quantity per batch. */
export type ReturnEntry = { qty: string; batches: Record<string, string> };

/** The quantity typed for a batch is in the LINE's unit; what was sold from it is base units / the line's factor. */
export function soldFromBatch(baseQty: string, factor: string): string {
  const b = parseUnits(baseQty, QTY_SCALE);
  const f = parseUnits(factor, QTY_SCALE);
  if (b === null || f === null || f === ZERO) return "0";
  return unitsToFixed(roundDiv(b * BigInt(10) ** BigInt(QTY_SCALE), f), QTY_SCALE).replace(/\.?0+$/, "");
}

/** True when the line asks which batches the goods go back to (sold from more than one). */
export const asksBatches = (l: Line) => l.batches.length > 1;

/** What a line returns, as the RPC's line: {original_line_id, qty, batches?}; null = nothing typed (or not a positive number). */
export function returnLine(l: Line, e: ReturnEntry | undefined): { originalLineId: string; qty: string; batches?: { batchId: string; qty: string }[] } | null {
  if (!e) return null;
  if (asksBatches(l)) {
    const parts = l.batches.map((b) => ({ batchId: b.batchId, qty: parseAmountInput(e.batches[b.batchId] ?? "") })).filter((p) => p.qty !== null && Number(p.qty) > 0) as { batchId: string; qty: string }[];
    if (parts.length === 0) return null;
    const qty = sumDecimal(parts.map((p) => p.qty), QTY_SCALE);
    return qty ? { originalLineId: l.id, qty, batches: parts } : null;
  }
  const q = parseAmountInput(e.qty);
  return q !== null && Number(q) > 0 ? { originalLineId: l.id, qty: q } : null;
}

/** The refund the form shows: each line's total x returned / sold, to the cent, added up. */
export function refundTotal(lines: Line[], picked: { originalLineId: string; qty: string }[]): string {
  let cents = ZERO;
  for (const p of picked) {
    const l = lines.find((x) => x.id === p.originalLineId);
    const total = l ? parseUnits(l.lineTotal, 2) : null;
    const sold = l ? parseUnits(l.qty, QTY_SCALE) : null;
    const back = parseUnits(p.qty, QTY_SCALE);
    if (total === null || sold === null || back === null || sold === ZERO) continue;
    cents += roundDiv(total * back, sold);
  }
  return unitsToFixed(cents, 2);
}
