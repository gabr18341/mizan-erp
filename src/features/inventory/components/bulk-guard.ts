// Guard of the bulk price update, kept per price list ABOVE the dialog (T003 Task 9a, fix round 2, N-2). Pure.
// The second line of defence (R40 / DB I-5): item_prices_bulk_update takes a request id, and the dialog retries an unknown outcome with the
// same id (safe). Once the dialog is closed that id is gone, and a new apply would be a NEW request that could raise the prices twice, so
// the lock must not live in dialog state (closing and reopening would forget it): the manager keeps it until the person confirms that they
// looked at the prices (release), or a retry from the dialog settles the outcome.

export type BulkGuard = Readonly<Record<string, true>>;

export const emptyGuard: BulkGuard = {};

export const isLocked = (g: BulkGuard, listId: string): boolean => g[listId] === true;

export const lock = (g: BulkGuard, listId: string): BulkGuard => ({ ...g, [listId]: true });

export function release(g: BulkGuard, listId: string): BulkGuard {
  const next = { ...g };
  delete next[listId];
  return next;
}

/** The dialog closed. If its request was still in flight the outcome is unknown from this moment: lock the list now, not only when the request ends. */
export const guardOnClose = (g: BulkGuard, listId: string, busy: boolean): BulkGuard => (busy && listId !== "" ? lock(g, listId) : g);

// m3-6: the guard outlives the component for the tab's session (browser Back, a client navigation, a reload), per company: after the
// dialog's request id is gone, this is what stops a second blind apply after an unknown outcome.
type SessionStore = Pick<Storage, "getItem" | "setItem" | "removeItem">;
export const guardStorageKey = (companyId: string) => `mizan.bulkGuard.${companyId}`;
const storageKey = guardStorageKey;

/** A stored guard's text read back: only `true` entries count; junk counts as none. */
export function parseGuard(raw: string | null | undefined): BulkGuard {
  if (!raw) return emptyGuard;
  try {
    const parsed: unknown = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object") return emptyGuard;
    return Object.fromEntries(Object.entries(parsed as Record<string, unknown>).filter(([, v]) => v === true).map(([k]) => [k, true as const]));
  } catch {
    return emptyGuard;
  }
}

/** The locks stored for this company; junk, or storage that throws (blocked, private mode), counts as none. */
export function readStoredGuard(store: SessionStore | null, companyId: string): BulkGuard {
  try {
    return parseGuard(store?.getItem(storageKey(companyId)));
  } catch {
    return emptyGuard;
  }
}

/** Keeps the guard for this company (removed when no list is locked); never throws. */
export function storeGuard(store: SessionStore | null, companyId: string, g: BulkGuard): void {
  try {
    if (Object.keys(g).length === 0) store?.removeItem(storageKey(companyId));
    else store?.setItem(storageKey(companyId), JSON.stringify(g));
  } catch { /* storage blocked: the lock then lasts as long as the page */ }
}

export const mergeGuards = (a: BulkGuard, b: BulkGuard): BulkGuard => ({ ...a, ...b });
