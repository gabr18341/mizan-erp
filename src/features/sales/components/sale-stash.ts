// What the sale form had on screen when the user left it to fix a prerequisite elsewhere (a dollar box, the rate, an item's price, the
// customer's data: nav N1 review N6, nav round N3 principle 2): kept in the tab's session storage and offered back when he returns to a
// blank form, so the typed lines survive the round trip. Pure (the storage is passed in).
import type { SaleLine, SalePayment } from "./sale-model";

export type SaleStash = {
  at: number; warehouseId: string; customerId: string; draftId: string | null;
  lines: Omit<SaleLine, "key">[]; payments: Omit<SalePayment, "key">[]; discount: string; notes: string;
};

/** Kept this long: a sale left for longer is not offered back. */
export const STASH_MS = 2 * 3_600_000;

export const stashKey = (companyId: string) => `mizan-sale-stash:${companyId}`;

type Store = Pick<Storage, "getItem" | "setItem" | "removeItem">;

/** Stores the form's content; an empty form (no line, no note) clears what was kept. */
export function keepSale(storage: Store, companyId: string, s: Omit<SaleStash, "at">, now: number): void {
  try {
    if (s.lines.length === 0 && s.notes.trim() === "") storage.removeItem(stashKey(companyId));
    else storage.setItem(stashKey(companyId), JSON.stringify({ ...s, at: now }));
  } catch {
    // storage full or off: nothing is kept (the leave guard warned)
  }
}

export function dropSale(storage: Store, companyId: string): void {
  try {
    storage.removeItem(stashKey(companyId));
  } catch {
    // nothing to drop
  }
}

/** The kept sale, when it is recent and well formed; else null. */
export function parseSale(raw: string | null, now: number): SaleStash | null {
  if (!raw) return null;
  try {
    const s = JSON.parse(raw) as SaleStash;
    if (typeof s?.at !== "number" || now - s.at > STASH_MS || now < s.at - 60_000) return null;
    if (typeof s.warehouseId !== "string" || typeof s.customerId !== "string" || !Array.isArray(s.lines) || !Array.isArray(s.payments)) return null;
    if (!s.lines.every((l) => l && typeof l.itemId === "string" && typeof l.itemUnitId === "string" && typeof l.qty === "string")) return null;
    if (!s.payments.every((p) => p && typeof p.method === "string" && typeof p.amount === "string")) return null;
    return { ...s, discount: typeof s.discount === "string" ? s.discount : "", notes: typeof s.notes === "string" ? s.notes : "",
      draftId: typeof s.draftId === "string" ? s.draftId : null };
  } catch {
    return null;
  }
}
