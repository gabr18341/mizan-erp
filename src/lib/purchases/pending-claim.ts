// A request about a claim that was sent and not judged yet, kept in the tab (T013 PR 3), as a receipt note's is (lib/inventory/pending-receipt.ts): the page may be reloaded or left
// before an answer says what became of it, and one intention is one claim, one settlement, one cancel. Kept by company, purchase, claim, what was asked for and PERSON: nobody sends
// another's request. In the page's first load: what it says decides what may be sent. Without storage the dialogs work as they did, for as long as the page stands.
import type { Store } from "@/lib/inventory/pending-receipt";

export type ClaimPlace = { companyId: string; /** "-": of no purchase (the report) */ invoiceId: string; /** null: a claim that is not there yet */ claimId: string | null; what: "new" | "settle" | "answer" | "claim" | /** T013 PR 4a: a distribution (its id in claimId; null: not there yet) */ "expense" | "expenseEdit" | "expenseCancel" | /** T013 PR 4b: an expense recorded from the window or the report; the cancel of a supplier's bill (its id in claimId) */ "expenseNew" | "billCancel"; userId: string };
/** `body`: the request itself, which goes again as it was. `view`: what the dialog showed when it went. */
export type PendingClaim = { body: { companyId: string; requestId: string }; view: unknown };

const keyOf = (at: ClaimPlace) => ["mizan-claim-1", at.companyId, at.invoiceId, at.claimId, at.what, at.userId].join(":");
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;

export function keepClaim(store: Store, at: ClaimPlace, p: PendingClaim): void {
  try { store?.setItem(keyOf(at), JSON.stringify(p)); } catch { /* full or forbidden */ }
}
export function dropClaim(store: Store, at: ClaimPlace): void {
  try { store?.removeItem(keyOf(at)); } catch { /* forbidden */ }
}
/** What cannot be read is removed. */
export function readClaim(store: Store, at: ClaimPlace): PendingClaim | null {
  let raw: string | null = null;
  try { raw = store?.getItem(keyOf(at)) ?? null; } catch { return null; }
  if (!raw) return null;
  try {
    const p = JSON.parse(raw) as PendingClaim;
    if (UUID.test(p.body.requestId) && p.body.companyId === at.companyId && typeof p.view === "object" && p.view) return p;
  } catch { /* not ours */ }
  dropClaim(store, at);
  return null;
}
