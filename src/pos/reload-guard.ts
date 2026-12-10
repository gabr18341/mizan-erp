// When the till reloads itself for a new build (fix wave 3 item 9, round 1 m5): only when idle, never right after a sale (the change
// due and the reprint button stay on screen for a while), and never in a loop. A reload served by the service worker's cached (old)
// page would find the same stale build again: one automatic reload per 10 minutes, then only the cashier's «reload now» button.
const KEY = "mizan-pos-auto-reload";
export const RELOAD_EVERY_MS = 10 * 60_000;
/** after a sale the till waits this long before an automatic reload */
export const AFTER_SALE_MS = 60_000;

type StorageLike = Pick<Storage, "getItem" | "setItem">;

/** May the till reload itself now? lastSaleAt: the time of the last sale on screen (null = none). */
export function mayAutoReload(store: StorageLike, nowMs: number, lastSaleAt: number | null): boolean {
  if (lastSaleAt !== null && nowMs - lastSaleAt < AFTER_SALE_MS) return false;
  const last = Number(store.getItem(KEY));
  return !(Number.isFinite(last) && last > 0 && nowMs - last < RELOAD_EVERY_MS);
}

/** Records an automatic reload (call right before window.location.reload()). */
export function markAutoReload(store: StorageLike, nowMs: number): void {
  store.setItem(KEY, String(nowMs));
}
