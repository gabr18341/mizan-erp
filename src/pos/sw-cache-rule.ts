// The service worker's rule for the till's cached page (src/sw.ts, fix wave 3 item 9), kept apart so a unit test can drive it:
// only the till's own page replaces the copy kept for offline reloads.
export type ResponseLike = { status: number; type: string; redirected: boolean; url: string };

/** A same-origin 200 for the very path requested, not reached through a redirect (never the sign-in page or an opaque redirect). */
export function isTillPage(requestUrl: string, r: ResponseLike): boolean {
  if (r.status !== 200 || r.type !== "basic" || r.redirected) return false;
  return new URL(r.url || requestUrl).pathname === new URL(requestUrl).pathname;
}
