// What the receiving form holds between two reads of the page (T013). Pure. The rules (fix round 1 of PR 2):
//  * the warehouse is the one the form was opened on, or the one the person chose. No read of the page changes it, and none fills in a quantity for another;
//  * a warehouse is opened once, by the person: only then are its quantities filled in, at all that is left. What a later read says may lower what is left and nothing else:
//    a quantity on the screen stays as it is, and is marked when it is now above what is left;
//  * a line that is done meanwhile stays, with nothing left of it: what the person sees, and what a refusal names, does not disappear.
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import type { ReceiptLine, ReceiptLoad, ReceiptWarehouse } from "@/types/receipt";
import { firstPart } from "./receipts";
import type { ReceiptPart } from "./receipts";

/** A warehouse as the person opened it: its lines, and what is typed for each. */
export type OpenWarehouse = ReceiptWarehouse & { parts: Record<string, ReceiptPart[]> };
/** `chosen`: null = the purchase goes into several and nobody chose yet. It may name a warehouse with nothing left (`opened` has none of it when it had nothing from the start). */
export type ReceiveForm = { chosen: string | null; opened: Record<string, OpenWarehouse> };

const units = (v: string) => parseUnits(v, 6) ?? BigInt(0);
const open = (w: ReceiptWarehouse): OpenWarehouse => ({ ...w, parts: Object.fromEntries(w.lines.map((l) => [l.invoiceLineId, [firstPart(l)]])) });

/** The person chooses a warehouse. One already opened comes back as it was left. */
export function choose(form: ReceiveForm, load: ReceiptLoad, warehouseId: string): ReceiveForm {
  const w = load.warehouses.find((x) => x.warehouseId === warehouseId);
  return { chosen: warehouseId, opened: form.opened[warehouseId] || !w ? form.opened : { ...form.opened, [warehouseId]: open(w) } };
}

/** The form as the page opens it: on the warehouse the address names, else on the only one there is; with several, on none. */
export function openForm(load: ReceiptLoad, asked: string | null | undefined): ReceiveForm {
  const none: ReceiveForm = { chosen: null, opened: {} };
  const first = asked ?? (load.warehouses.length === 1 ? load.warehouses[0].warehouseId : null);
  return first ? choose(none, load, first) : none;
}

/** A line after another read: what is left of it only falls (null = it is done, or its purchase is no longer in force). */
function lowered(l: ReceiptLine, now: ReceiptLine | null): ReceiptLine {
  if (!now) return { ...l, received: unitsToFixed(units(l.ordered) - units(l.short), 6).replace(/\.?0+$/, "") || "0", remaining: "0", remainingBase: "0" };
  return units(now.remainingBase) < units(l.remainingBase) ? { ...l, received: now.received, short: now.short, remaining: now.remaining, remainingBase: now.remainingBase } : l;
}

/** The page was read again. The chosen warehouse, the lines and everything typed stay. */
export function reread(form: ReceiveForm, load: ReceiptLoad): ReceiveForm {
  return { chosen: form.chosen, opened: Object.fromEntries(Object.entries(form.opened).map(([id, w]) => {
    const now = load.warehouses.find((x) => x.warehouseId === id);
    return [id, { ...w, earliestDate: now?.earliestDate ?? w.earliestDate, lines: w.lines.map((l) => lowered(l, now?.lines.find((x) => x.invoiceLineId === l.invoiceLineId) ?? null)) }];
  })) };
}

/** Something is left to receive in this warehouse, as far as the form knows. */
export const hasRest = (w: Pick<ReceiptWarehouse, "lines"> | undefined): boolean => !!w && w.lines.some((l) => units(l.remainingBase) > BigInt(0));
export const setParts = (form: ReceiveForm, warehouseId: string, lineId: string, change: (parts: ReceiptPart[]) => ReceiptPart[]): ReceiveForm => {
  const w = form.opened[warehouseId];
  return { ...form, opened: { ...form.opened, [warehouseId]: { ...w, parts: { ...w.parts, [lineId]: change(w.parts[lineId]) } } } };
};
