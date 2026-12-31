// A receipt note that was sent and not judged yet, kept in the tab (T013): the page may be drawn again, reloaded or left before an answer says what became of it, and
// one intention is one note. Kept by company, purchase, warehouse and PERSON: nobody sends another's request. Ids, quantities, batches, dates and the two short texts
// of the form itself (the same request must go again as it was), no price. Rare: what reads one back is loaded only then (kept-receipt.ts). Without storage the form works as it did, for as long as the page stands.
import type { ReceiptNoteInput } from "@/types/receipt";

/** `lost`: it may have been recorded, so only the same request may go. Otherwise it was refused before anything was done (the session was over): what was typed, no more. */
export type PendingNote = { body: ReceiptNoteInput; lost: boolean };
export type Store = Storage | null;
export type KeptAt = { companyId: string; invoiceId: string; /** null = any of the purchase */ warehouseId: string | null; userId: string };
const PREFIX = "mizan-receipt";
export const keyOf = (b: ReceiptNoteInput) => [PREFIX, b.companyId, b.invoiceId, b.warehouseId, b.by].join(":");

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

// The id alone of a request that has no answer, for all the browser's tabs (P2-21): a second tab that sends something for the same purchase, warehouse and person sends it
// under the SAME id, and the database makes one note of an id, whichever arrives first. It is what remains of a request that was let go, too (P2-20): should it still arrive,
// it meets the id taken. Ids only, so it may outlive the tab.
const idKey = (at: KeptAt) => ["mizan-receipt-id", at.companyId, at.invoiceId, at.warehouseId, at.userId].join(":");
const placeOf = (b: ReceiptNoteInput): KeptAt => ({ ...b, userId: b.by ?? "" });
/** The browser's storage; null where it is forbidden. */
export function browserStore(): Store {
  try { return window.localStorage; } catch { return null; }
}
export function hold(store: Store, body: ReceiptNoteInput): void {
  try { store?.setItem(idKey(placeOf(body)), body.requestId); } catch { /* full or forbidden */ }
}
/** This request was judged, or did nothing: only its own id goes. */
export function release(store: Store, body: ReceiptNoteInput): void {
  if (heldId(store, placeOf(body)) !== body.requestId) return;
  try { store?.removeItem(idKey(placeOf(body))); } catch { /* forbidden */ }
}
export function heldId(store: Store, at: KeptAt): string | null {
  try {
    const id = at.warehouseId ? store?.getItem(idKey(at)) : null;
    return id && /^[0-9a-f-]{36}$/.test(id) ? id : null;
  } catch {
    return null;
  }
}

/** The keys under which something is kept there, whoever kept it. */
export function keptKeys(store: Store, at: Omit<KeptAt, "userId">): string[] {
  try {
    const start = [PREFIX, at.companyId, at.invoiceId, at.warehouseId ?? ""].join(":");
    return Object.keys(store ?? {}).filter((k) => k.startsWith(start));
  } catch {
    return [];
  }
}
