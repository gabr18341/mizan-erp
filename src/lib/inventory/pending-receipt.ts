// A receipt note that was sent and not judged yet, kept in the tab (T013): the page may be drawn again, reloaded or left before an answer says what became of it, and
// one intention is one note. Kept by company, purchase, warehouse and PERSON: nobody sends another's request. Ids, quantities, batches, dates and the two short texts
// of the form itself (the same request must go again as it was), no price. Without storage the form works as it did, for as long as the page stands.
import type { ReceiptNoteInput } from "@/types/receipt";

/** `lost`: it may have been recorded, so only the same request may go. Otherwise it was refused before anything was done (the session was over): what was typed, no more. */
export type PendingNote = { body: ReceiptNoteInput; lost: boolean };
type Store = Storage | null;
const PREFIX = "mizan-receipt";
const keyOf = (b: ReceiptNoteInput) => [PREFIX, b.companyId, b.invoiceId, b.warehouseId, b.by].join(":");

/** The tab's storage; null where the browser forbids it. */
export function tabStore(): Store {
  try { return window.sessionStorage; } catch { return null; }
}
export function keepPending(store: Store, p: PendingNote): void {
  try { store?.setItem(keyOf(p.body), JSON.stringify(p)); } catch { /* full or forbidden */ }
}
export function dropPending(store: Store, body: ReceiptNoteInput): void {
  try { store?.removeItem(keyOf(body)); } catch { /* forbidden */ }
}

const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const ids = (...v: unknown[]) => v.every((x) => typeof x === "string" && UUID.test(x));
const texts = (...v: unknown[]) => v.every((x) => x === undefined || typeof x === "string");
function read(raw: string | null, key: string): PendingNote | null {
  try {
    const p = JSON.parse(raw ?? "") as PendingNote, b = p.body;
    return typeof p.lost === "boolean" && ids(b.companyId, b.requestId, b.invoiceId, b.warehouseId, b.by) && texts(b.noteDate, b.deliveredBy, b.notes) && keyOf(b) === key
      && b.lines.length > 0 && b.lines.every((l) => ids(l.invoiceLineId, l.unitId) && typeof l.qty === "string" && texts(l.batchNo, l.expiryDate)) ? p : null;
  } catch {
    return null;
  }
}

/** This person's request for the warehouse (null = any of the purchase), and whether another person's may have been recorded there. What cannot be read is removed. */
export function findPending(store: Store, at: { companyId: string; invoiceId: string; warehouseId: string | null; userId: string }): { mine: PendingNote | null; others: boolean } {
  const found: { mine: PendingNote | null; others: boolean } = { mine: null, others: false };
  try {
    const start = [PREFIX, at.companyId, at.invoiceId, ...(at.warehouseId ? [at.warehouseId] : []), ""].join(":");
    const keys = Array.from({ length: store?.length ?? 0 }, (_, i) => store!.key(i)).filter((k) => k?.startsWith(start)) as string[];
    for (const key of keys) {
      const p = read(store!.getItem(key), key);
      if (!p) store!.removeItem(key);
      else if (p.body.by !== at.userId) found.others ||= p.lost;
      else if (!found.mine?.lost) found.mine = p;
    }
  } catch { /* forbidden */ }
  return found;
}
