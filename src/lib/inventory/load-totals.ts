// T009: the load of a paper (an order, a transfer): the weight and the volume of its lines, from each item's value per base unit.
import { parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";

const SCALE = 6;
export type LoadLine = { baseQty: string | number; weightKg?: string | number | null; volumeM3?: string | number | null };
/** `partial`: another line's item has no value, so the total is not of every line. */
export type LoadTotal = { total: string; partial: boolean };
export type Load = { weight: LoadTotal | null; volume: LoadTotal | null };

export const trimQty = (s: string) => (s.includes(".") ? s.replace(/0+$/, "").replace(/\.$/, "") : s);

function sum(lines: readonly LoadLine[], of: (l: LoadLine) => string | number | null | undefined): LoadTotal | null {
  let units = BigInt(0), n = 0;
  for (const l of lines) {
    const each = of(l);
    if (each === null || each === undefined) continue;
    const q = parseUnits(String(l.baseQty), SCALE), v = parseUnits(String(each), SCALE);
    if (q === null || v === null) continue;
    units += q * v;
    n += 1;
  }
  return n === 0 ? null : { total: trimQty(unitsToFixed(roundDiv(units, BigInt(10 ** SCALE)), SCALE)), partial: n < lines.length };
}

/** null where no line has a value: the paper then says nothing about it. */
export const loadTotals = (lines: readonly LoadLine[]): Load => ({ weight: sum(lines, (l) => l.weightKg), volume: sum(lines, (l) => l.volumeM3) });
