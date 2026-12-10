// Which account this browser's till may trust OFFLINE (nav N4b round 1, ruling D3). The till never takes its cached `me` on trust: online it
// waits for the server (bootstrap / delta) to name the account signed in; offline it may fall back to the cached account ONLY when this
// marker says that account is the one whose session is still in this browser. The marker (localStorage, one per browser, never a secret:
// a user id) is:
//   - written by the till when the server confirmed the account in a page load (rememberTillSession);
//   - removed by every sign-out (the till's hand-over, the app's «خروج») and every sign-in in the browser (forgetTillSession);
//   - removed by any app page whose signed-in user is another account (checkTillSession, the app shell: a sign-in through an e-mailed
//     link lands there).
// So after any change of session the cached account cannot unlock offline: the till stays locked until it is online.
export const TILL_SESSION_KEY = "mizan-pos-session";

type Store = Pick<Storage, "getItem" | "setItem" | "removeItem">;

const safe = <T,>(fn: () => T, fallback: T): T => {
  try {
    return fn();
  } catch {
    return fallback;
  }
};

export function rememberTillSession(s: Store | null | undefined, userId: string): void {
  safe(() => s?.setItem(TILL_SESSION_KEY, userId), undefined);
}

export function forgetTillSession(s: Store | null | undefined): void {
  safe(() => s?.removeItem(TILL_SESSION_KEY), undefined);
}

/** true = the marker names this user: its session is the one in this browser since the server last confirmed it */
export function tillSessionIs(s: Store | null | undefined, userId: string | null | undefined): boolean {
  return !!userId && safe(() => s?.getItem(TILL_SESSION_KEY) === userId, false);
}

/** An app page signed in as `userId`: a marker of another account is stale (a sign-in happened since) and goes. */
export function checkTillSession(s: Store | null | undefined, userId: string): void {
  safe(() => {
    const v = s?.getItem(TILL_SESSION_KEY);
    if (v && v !== userId) s?.removeItem(TILL_SESSION_KEY);
  }, undefined);
}
