// Signing out from the till (owner decision O41, nav N4b): the only way out of the till's account, used by «سلّم الوردية / خروج» after the
// shift is closed and the queue uploaded, and by the screens a foreign queue or shift shows (where this member has nothing unsent). It
// signs the session out, forgets what this tab kept for this member (the till's unlocked cashier, a kept sale of the back office), then
// opens the sign-in page that brings the next account back to this till.
import { forget } from "@/components/ui/notify-store";
import { logoutAction } from "@/features/platform/actions";
import { dropSales } from "@/features/sales/components/sale-stash-drop";
import { forgetTillSession } from "@/lib/pos/till-session";
import { cashierKey } from "@/pos/hand-over";
import { forgetSignedIn } from "@/pos/local-repository";
import type { PosDb } from "@/pos/local-repository";

/**
 * false = the sign-out failed (offline, server away): nothing was forgotten, the till stays as it is. After a sign-out the device also
 * forgets whose session it held and its parked carts (round 1, I4 / D4), and the browser's offline-trust marker, so the next page load
 * waits for the server to name the next account.
 */
export async function signOutOfTill(terminalId: string, db: PosDb): Promise<boolean> {
  const res = await logoutAction().catch(() => null);
  if (!res?.ok) return false;
  await forgetSignedIn(db).catch(() => 0);
  forgetTillSession(window.localStorage);
  forget();
  dropSales(window.sessionStorage);
  window.sessionStorage.removeItem(cashierKey(terminalId));
  // a full load on purpose: the session cookies are gone, and the till keeps no client state across accounts
  // eslint-disable-next-line @next/next/no-location-assign-relative-destination
  window.location.assign(`/login?next=${encodeURIComponent(window.location.pathname + window.location.search)}`);
  return true;
}
