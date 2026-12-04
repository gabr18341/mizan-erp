// What a modal dialog does when the browser closes it natively (Escape pressed three times in Chromium, the Android back gesture).
// A dialog that must stay open (dismissible=false: a request is in flight) is shown again and the parent is not told it closed.
export const nativeCloseAction = (dismissible: boolean): "close" | "reopen" => (dismissible ? "close" : "reopen");

/** How long a dialog waits on a request before it says there is no answer yet and lets the person close it (m3-5). */
export const PENDING_STALL_MS = 60_000;

/** A dialog is locked while its request is pending, until the wait has stalled: then it can be closed (the outcome is unknown). */
export const dialogLocked = (pending: boolean, stalled: boolean): boolean => pending && !stalled;

/** Calls `onStall` once after `ms`; the returned function cancels it. */
export function startStallTimer(ms: number, onStall: () => void): () => void {
  const id = setTimeout(onStall, ms);
  return () => clearTimeout(id);
}
