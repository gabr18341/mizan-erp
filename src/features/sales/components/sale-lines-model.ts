import type { LookupItem } from "@/types/inventory";
import { unitPrice } from "./sale-model";
import type { InvoicePricing, SaleLine, SaleUnit } from "./sale-model";
import { startUnit } from "@/lib/inventory/start-unit";

// The line logic of the sale line editor (SaleLinesEditor), pure: the unit a picked item comes in, its price, the reprice after the price
// list or the currency changed, and a line's problem key. Moved out of SaleForm (Task 7) so the quote screen uses the same rules.
// The line arithmetic itself stays in sale-model.ts; its line exports are re-exported here, so both import paths work.
export { addLine, applyListPrices, lineTotal, saleFigures, unitPrice } from "./sale-model";
export type { InvoicePricing, LineFigures, SaleFigures, SaleLine, TaxRef } from "./sale-model";

type Unit = LookupItem["units"][number];

/** The price a lookup unit carries, as unitPrice reads it (null = the list has none). */
const priceOf = (unit: Unit | undefined) => (unit?.price ? { amount: unit.price.amount, currency: unit.price.currency, native: unit.price.native } : null);

/** A unit as a line shows it: its price, and its lowest price converted the same way (a floor that cannot be converted now is left to the server). */
function saleUnit(u: Unit, pricing: InvoicePricing): SaleUnit {
  const min = u.minPrice ? unitPrice(u.minPrice, pricing).price : null;
  return { itemUnitId: u.itemUnitId, name: u.nameAr, factor: String(u.factor), ...unitPrice(priceOf(u), pricing), ...(min !== null ? { min } : {}) };
}
/** What a line keeps of its item's units: the lowest price of its own, and the choice when there is one. */
function unitsOf(item: LookupItem, itemUnitId: string, pricing: InvoicePricing): Pick<SaleLine, "min" | "units"> {
  const all = item.units.map((u) => saleUnit(u, pricing));
  const min = all.find((u) => u.itemUnitId === itemUnitId)?.min;
  return { ...(min !== undefined ? { min } : {}), ...(all.length > 1 ? { units: all } : {}) };
}

/** A picked or scanned item in the unit its line starts in (startUnit: the scan's, else the item's sale unit, else the base unit); null = it has no unit. */
export function pickedLine(item: LookupItem, pricing: InvoicePricing): Omit<SaleLine, "key" | "qty"> | null {
  const unit = startUnit(item, "sale");
  if (!unit) return null;
  const p = unitPrice(priceOf(unit), pricing);
  return { itemId: item.id, itemUnitId: unit.itemUnitId, name: item.nameAr, unitName: unit.nameAr, code: item.code, taxId: item.taxId ?? null, factor: String(unit.factor), ...(item.kind === "service" ? { service: true } : {}), ...p, ...unitsOf(item, unit.itemUnitId, pricing) };
}

/** The line in another of its units: that unit's price, and its lowest one. */
export function changeUnit(l: SaleLine, itemUnitId: string): SaleLine {
  const u = l.units?.find((x) => x.itemUnitId === itemUnitId);
  return u ? { ...l, itemUnitId, unitName: u.name, price: u.price, priceIssue: u.priceIssue, min: u.min ?? null, ...(u.factor ? { factor: u.factor } : {}) } : l;
}

/** The item codes to look up again when the lines are priced from another list (each once). */
export const repriceCodes = (lines: SaleLine[]): string[] => [...new Set(lines.map((l) => l.code).filter((c): c is string => !!c))];

/**
 * Every line priced again from the items `found` under the new list. `changed` counts the lines (as they were when the reprice started)
 * whose price or price issue moves. `apply` is a state updater for the lines as they are when the answer comes: a line picked while the
 * prices were read is priced already from the new list and is left as it is (the `found.has` guard, R1-m-2).
 */
export function repriceLines(lines: SaleLine[], found: Map<string, LookupItem>, pricing: InvoicePricing): { changed: number; apply: (ls: SaleLine[]) => SaleLine[] } {
  const priced = (l: SaleLine) => unitPrice(priceOf(found.get(l.itemId)?.units.find((u) => u.itemUnitId === l.itemUnitId)), pricing);
  const changed = lines.filter((l) => { const p = priced(l); return p.price !== l.price || p.priceIssue !== (l.priceIssue ?? null); }).length;
  return { changed, apply: (ls) => ls.map((l) => { const item = found.get(l.itemId); return item ? { ...l, ...priced(l), min: undefined, ...unitsOf(item, l.itemUnitId, pricing) } : l; }) };
}

/** A failed reprice: every line is marked, so the sale is not sent until the prices are read again (review I-1). */
export const markRepriceFailed = (ls: SaleLine[]): SaleLine[] => ls.map((l) => ({ ...l, priceIssue: "repriceFailed" as const }));

/** The message key (under sales.sale) of a line's own problem; a pound-priced item on a dollar invoice needs the rate (nav round N1). */
export function lineProblemKey(problem: string | undefined, currency: "SDG" | "USD"): string | undefined {
  if (!problem) return undefined;
  return problem === "noRate" && currency === "USD" ? "lineProblem.noRateUsdInvoice" : `lineProblem.${problem}`;
}

/** The server's line errors (by line number, from 1) as the editor takes them: by line key. */
export function lineErrorsByKey(lines: SaleLine[], byNumber: Record<number, string | undefined>): Record<string, string> {
  const out: Record<string, string> = {};
  lines.forEach((l, i) => {
    const e = byNumber[i + 1];
    if (e) out[l.key] = e;
  });
  return out;
}
