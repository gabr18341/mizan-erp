// Guard of the bulk price update, kept per price list ABOVE the dialog (T003 Task 9a, fix round 2, N-2). Pure.
// item_prices_bulk_update has no request id yet: when an apply's outcome is unknown, applying again blindly could raise the prices twice.
// The lock therefore must not live in dialog state (closing and reopening would forget it): the manager keeps it until the person
// confirms that they looked at the prices (release).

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
