// The kept sales of this tab (sale-stash.ts) forgotten at sign-out or when another company is opened (review N3 I-1). Its own tiny module:
// the app shell loads it on every page, never the rest of the stash.
export const SALE_STASH_PREFIX = "mizan-sale-stash:";

/**
 * Set by the sign-out's clear (nav N3 re-review N-1): the sale form that unmounts AFTER it (the user signed out from the form) keeps
 * nothing back. Lifted when a sale form mounts again (thawStash: the next sign-in), so it never stops a later member's form.
 */
let frozen = false;
export const isStashFrozen = (): boolean => frozen;
export function thawStash(): void {
  frozen = false;
}

/** Forgets every kept sale (sign-out), or every one of another company than `except`. Session storage is per tab. */
export function dropSales(storage: Pick<Storage, "key" | "length" | "removeItem">, except?: string): void {
  if (!except) frozen = true;
  try {
    const keys: string[] = [];
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i);
      if (k && k.startsWith(SALE_STASH_PREFIX) && (!except || !k.startsWith(`${SALE_STASH_PREFIX}${except}:`))) keys.push(k);
    }
    for (const k of keys) storage.removeItem(k);
  } catch {
    // nothing to drop
  }
}
