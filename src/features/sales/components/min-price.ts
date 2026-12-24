import { mulUnits, parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";
import { parseAmountInput } from "@/lib/money/parse";
import type { SaleFigures, SaleLine } from "./sale-model";

export type BelowMin = { key: string; name: string; unitName: string; net: string; min: string };

/**
 * The lines sold for less than their item's lowest price, by the server's comparison (private.min_price_lines): the line after its share of the invoice
 * discount and before a tax on top, against round(quantity x lowest price, 2). A hint while the document is written: the post decides and asks for the approval.
 */
export function belowMinimum(lines: SaleLine[], figures: SaleFigures): BelowMin[] {
  return lines.flatMap((l, i) => {
    const f = figures.lines[i];
    const qty = parseAmountInput(l.qty);
    if (!f || !l.min || qty === null) return [];
    const after = (parseUnits(f.gross, 2) ?? BigInt(0)) - (parseUnits(f.discount, 2) ?? BigInt(0));
    const floor = mulUnits(qty, l.min, 2);
    const q = parseUnits(qty, 6);
    if (floor === null || q === null || q <= BigInt(0) || after >= floor) return [];
    return [{ key: l.key, name: l.name, unitName: l.unitName, net: unitsToFixed(roundDiv(after * BigInt(1_000_000), q), 2), min: l.min }];
  });
}
