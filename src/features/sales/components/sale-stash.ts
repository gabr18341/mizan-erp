// What the sale form had on screen when the user left it to fix a prerequisite elsewhere (a dollar box, the rate, an item's price, the
// customer's data: nav N1 review N6, nav round N3 principle 2): kept in the tab's session storage and offered back when he returns to a
// blank form, so the typed lines survive the round trip. Pure (the storage is passed in).
// Review N3 I-1: kept per company, member and branch, and offered back to that member only (a shared shop computer: the next cashier never
// sees it); never the payment receipt image of the one who uploaded it; cleared on sign-out and when another company is opened.
import type { SaleLine, SalePayment } from "./sale-model";

export type SaleStash = {
  at: number; userId: string; warehouseId: string; customerId: string; draftId: string | null;
  lines: Omit<SaleLine, "key">[]; payments: Omit<SalePayment, "key">[]; discount: string; notes: string;
};

/** Whose sale it is: the signed-in member and the branch the shell shows ("all" = no branch chosen). */
export type StashScope = { userId: string; branch: string };

/** Kept this long: a sale left for longer is not offered back. */
export const STASH_MS = 2 * 3_600_000;

import { isStashFrozen, SALE_STASH_PREFIX as PREFIX } from "./sale-stash-drop";
export { dropSales } from "./sale-stash-drop";
export const stashKey = (companyId: string, scope: StashScope) => `${PREFIX}${companyId}:${scope.userId}:${scope.branch}`;

type Store = Pick<Storage, "getItem" | "setItem" | "removeItem">;

/** Stores the form's content (never an uploaded receipt image); an empty form (no line, no note) clears what was kept. */
export function keepSale(storage: Store, companyId: string, scope: StashScope, s: Omit<SaleStash, "at" | "userId">, now: number): void {
  if (isStashFrozen()) return; // signed out: the form's last keep after the clear writes nothing (nav N3 re-review N-1)
  try {
    if (s.lines.length === 0 && s.notes.trim() === "") storage.removeItem(stashKey(companyId, scope));
    else {
      const payments = s.payments.map((p) => ({ ...p, attachmentPath: null }));
      storage.setItem(stashKey(companyId, scope), JSON.stringify({ ...s, payments, userId: scope.userId, at: now }));
    }
  } catch {
    // storage full or off: nothing is kept (the leave guard warned)
  }
}

export function dropSale(storage: Store, companyId: string, scope: StashScope): void {
  try {
    storage.removeItem(stashKey(companyId, scope));
  } catch {
    // nothing to drop
  }
}

/** Every branch's copy of this member's sale in this company: once it is posted none may be offered back (a second invoice). */
export function dropMine(storage: Pick<Storage, "key" | "length" | "removeItem">, companyId: string, userId: string): void {
  try {
    const keys = Array.from({ length: storage.length }, (_, i) => storage.key(i)).filter((k) => k?.startsWith(stashKey(companyId, { userId, branch: "" })));
    for (const k of keys) storage.removeItem(k!);
  } catch {
    // nothing to drop
  }
}

/** The kept sale, when it is this member's, recent and well formed; else null. */
export function parseSale(raw: string | null, now: number, userId: string): SaleStash | null {
  if (!raw) return null;
  try {
    const s = JSON.parse(raw) as SaleStash;
    if (typeof s?.at !== "number" || now - s.at > STASH_MS || now < s.at - 60_000) return null;
    if (s.userId !== userId) return null;
    if (typeof s.warehouseId !== "string" || typeof s.customerId !== "string" || !Array.isArray(s.lines) || !Array.isArray(s.payments)) return null;
    if (!s.lines.every((l) => l && typeof l.itemId === "string" && typeof l.itemUnitId === "string" && typeof l.qty === "string")) return null;
    if (!s.payments.every((p) => p && typeof p.method === "string" && typeof p.amount === "string")) return null;
    return { ...s, discount: typeof s.discount === "string" ? s.discount : "", notes: typeof s.notes === "string" ? s.notes : "",
      draftId: typeof s.draftId === "string" ? s.draftId : null, payments: s.payments.map((p) => ({ ...p, attachmentPath: null })) };
  } catch {
    return null;
  }
}
