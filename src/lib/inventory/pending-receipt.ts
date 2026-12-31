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
/** The keys under which something is kept there, whoever kept it. */
export function keptKeys(store: Store, at: Omit<KeptAt, "userId">): string[] {
  try {
    const start = [PREFIX, at.companyId, at.invoiceId, at.warehouseId ?? ""].join(":");
    return Object.keys(store ?? {}).filter((k) => k.startsWith(start));
  } catch {
    return [];
  }
}
