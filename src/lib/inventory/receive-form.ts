// What the receiving form holds between two reads of the page (T013). Pure. The rules (fix round 1 of PR 2):
//  * the warehouse is the one the form was opened on, or the one the person chose. No read of the page changes it, and none fills in a quantity for another;
//  * a warehouse is opened once, by the person: only then are its quantities filled in, at all that is left. What is left then follows every later read, down (a colleague
//    received) and up (a note was cancelled); a quantity on the screen, typed or empty, never does: it stays, and is marked when it is above what is left;
//  * a line that has goods again, and had none when the warehouse was opened, comes with an empty quantity;
//  * a line that is done meanwhile stays, with nothing left of it: what the person sees, and what a refusal names, does not disappear.
import type { ActionResult, ErrorCode } from "@/lib/actions/result";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import type { ReceiptLine, ReceiptLoad, ReceiptNoteInput, ReceiptWarehouse } from "@/types/receipt";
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

/** A line after another read: what is left of it is what the server says now (null = it is done, or its purchase is no longer in force). */
function follow(l: ReceiptLine, now: ReceiptLine | null): ReceiptLine {
  if (!now) return { ...l, received: unitsToFixed(units(l.ordered) - units(l.short), 6).replace(/\.?0+$/, "") || "0", remaining: "0", remainingBase: "0" };
  return { ...l, received: now.received, short: now.short, remaining: now.remaining, remainingBase: now.remainingBase };
}

/** The page was read again. The chosen warehouse, the lines and everything typed stay. */
export function reread(form: ReceiveForm, load: ReceiptLoad): ReceiveForm {
  const opened = { ...form.opened };
  // the form stands on a warehouse that had nothing to open, and has now
  const back = load.warehouses.find((x) => x.warehouseId === form.chosen);
  if (back && !opened[back.warehouseId]) opened[back.warehouseId] = { ...back, lines: [], parts: {} };
  return { chosen: form.chosen, opened: Object.fromEntries(Object.entries(opened).map(([id, w]) => {
    const now = load.warehouses.find((x) => x.warehouseId === id);
    const more = (now?.lines ?? []).filter((x) => !w.parts[x.invoiceLineId]);
    return [id, { ...w, earliestDate: now?.earliestDate ?? w.earliestDate,
      lines: [...w.lines.map((l) => follow(l, now?.lines.find((x) => x.invoiceLineId === l.invoiceLineId) ?? null)), ...more],
      parts: { ...w.parts, ...Object.fromEntries(more.map((l) => [l.invoiceLineId, [{ ...firstPart(l), qty: "" }]])) } }];
  })) };
}

/**
 * The form as a kept request left it: its quantities, whatever is left now. The server names only what is still to arrive, so a line, or the warehouse, that this very
 * request may have finished stands under `gone` until it is judged. `gone` null = the request recorded nothing: only what can still be received comes back.
 */
export function restored(load: ReceiptLoad, body: ReceiptNoteInput, gone: { nameAr: string; nameEn: string | null } | null): ReceiveForm | null {
  const id = body.warehouseId;
  const now = load.warehouses.find((x) => x.warehouseId === id) ?? (gone && { ...gone, warehouseId: id, earliestDate: null, lines: [] });
  if (!now) return null;
  const parts: Record<string, ReceiptPart[]> = Object.fromEntries(now.lines.map((l) => [l.invoiceLineId, []]));
  const lines = [...now.lines];
  body.lines.forEach((l, i) => {
    if (!parts[l.invoiceLineId]) {
      if (!gone) return;
      parts[l.invoiceLineId] = [];
      lines.push({ ...gone, invoiceLineId: l.invoiceLineId, lineNo: 0, itemId: "", code: "", unitId: l.unitId, units: [{ unitId: l.unitId, nameAr: "", nameEn: null, factor: "1", allowsFractions: true }],
        ordered: "", received: "", short: "0", remaining: "0", remainingBase: "0", trackBatches: !!l.batchNo });
    }
    parts[l.invoiceLineId].push({ key: `k${i}`, unitId: l.unitId, qty: l.qty, batchNo: l.batchNo ?? "", expiryDate: l.expiryDate ?? "" });
  });
  for (const l of now.lines) if (parts[l.invoiceLineId].length === 0) parts[l.invoiceLineId].push({ ...firstPart(l), qty: "" });
  return { chosen: id, opened: { [id]: { ...now, lines, parts } } };
}
/** The request was judged: what stood on the screen for its sake alone leaves. */
export function settled(form: ReceiveForm): ReceiveForm {
  return { chosen: form.chosen, opened: Object.fromEntries(Object.entries(form.opened).flatMap(([id, w]) => {
    const lines = w.lines.filter((l) => l.itemId !== "");
    return lines.length > 0 ? [[id, { ...w, lines, parts: Object.fromEntries(lines.map((l) => [l.invoiceLineId, w.parts[l.invoiceLineId]])) }]] : [];
  })) };
}

/** Refusals that another person lifts: the owner gives the right back, or renews the subscription. */
export const NO_RIGHT: readonly ErrorCode[] = ["NOT_A_MEMBER", "INSUFFICIENT_PERMISSION", "BRANCH_OUT_OF_SCOPE", "SUBSCRIPTION_READ_ONLY"];
/** Answers given before the server looks for the note an earlier press of the same request made (receipt_note_post: the session and the rights come first), or by no judge at all. */
const UNJUDGED: readonly ErrorCode[] = ["NOT_AUTHENTICATED", "MFA_REQUIRED", "RATE_LIMITED", "UNKNOWN", ...NO_RIGHT];
/** Does this answer settle the request that was sent? Else what an earlier press of it recorded is still not known, and only the same request may go again. */
export const judges = (res: ActionResult<unknown>): boolean => res.ok || !UNJUDGED.includes(res.code);

/** Something is left to receive in this warehouse, as far as the form knows. */
export const hasRest = (w: Pick<ReceiptWarehouse, "lines"> | undefined): boolean => !!w && w.lines.some((l) => units(l.remainingBase) > BigInt(0));
export const setParts = (form: ReceiveForm, warehouseId: string, lineId: string, change: (parts: ReceiptPart[]) => ReceiptPart[]): ReceiveForm => {
  const w = form.opened[warehouseId];
  return { ...form, opened: { ...form.opened, [warehouseId]: { ...w, parts: { ...w.parts, [lineId]: change(w.parts[lineId]) } } } };
};
