import { safeNext } from "./safe-next";

// T010: a device whose session was closed somewhere else (an invitation joined, a password changed, signed out everywhere) still holds a token that looks
// valid: with an asymmetric signing key it is verified here, without asking Supabase Auth. The API refuses it (private.check_request: 401, PT401). This file is
// how the app recognises that answer, wherever it comes, and where it sends the device: /auth/closed, which clears what is left of the session and opens the
// sign-in page with one sentence.

/** «The API refused this session»: set by a route handler and by the proxy, for the next page that is opened. */
export const CLOSED_COOKIE = "mz_closed";
/** The page a request belongs to, written by the proxy for the server's reads (never taken from the browser). */
export const PATH_HEADER = "x-mz-path";
export const CLOSED_REASON = "session_closed";
/** On the answer to a form that was pressed without a session: the proxy says so, whatever the action answers. */
export const CLOSED_HEADER = "x-mz-closed";
const AUTH_COOKIE = /^sb-.+-auth-token(\.\d+)?$/;

export const isAuthCookie = (name: string): boolean => AUTH_COOKIE.test(name);
/**
 * Does this 401 to a question of the browser say that the session is over? Only when that is known (PX-10): the answer took the session's cookies away (or there were
 * none), or a route handler gave it, after it asked the database (its answers are private). A 401 of the proxy that leaves the session where it is says only that Supabase
 * Auth is busy or cannot be reached. `cookies` = document.cookie once the answer is there.
 */
export const knownOver = (res: Response, cookies: string): boolean =>
  res.status === 401 && (/\bprivate\b/.test(res.headers.get("cache-control") ?? "") || !cookies.split(/;\s*/).some((c) => isAuthCookie(c.split("=")[0])));
/** Where a device goes whose session was closed; it comes back to `next` after the sign-in. A session that is alive after all goes straight to `next`. */
export const closedHref = (next: string): string => {
  const to = safeNext(next);
  return to === "/" ? "/auth/closed" : `/auth/closed?next=${encodeURIComponent(to)}`;
};
/** The sign-in page with its one sentence. */
export const closedLogin = (next: string): string => {
  const to = safeNext(next);
  return to === "/" ? "/login?closed=1" : `/login?closed=1&next=${encodeURIComponent(to)}`;
};

/** Supabase Auth gave no answer about the session: it cannot be reached, it is busy (429), or what answered in its place is not its JSON (AuthUnknownError). Then nobody knows whether the session lives, and it is not «closed». */
export const authSilent = (e: { name?: string; status?: number } | null | undefined): boolean => e?.name === "AuthRetryableFetchError" || e?.name === "AuthUnknownError" || e?.status === 429;
/** auth-js throws a session away whose renewal is answered «busy»: whoever writes the cookies asks this about each answer, and then keeps them. */
export const renewalBusy = (input: RequestInfo | URL, res: Response): boolean =>
  res.status === 429 && String(input instanceof Request ? input.url : input).includes("/auth/v1/token?");

/** Is this answer of the data API «your session is closed»? Not: a token that ran out (it is renewed), a wrong key, a right that is missing. */
export async function saysClosed(res: Response): Promise<boolean> {
  if (res.status !== 401) return false;
  const text = await res.clone().text().catch(() => "");
  if (text) {
    try {
      return (JSON.parse(text) as { code?: unknown } | null)?.code === "PT401";
    } catch {
      return false;
    }
  }
  // a count asked with HEAD has no body: PostgREST names the error in a header
  return /error=PT401\b/.test(res.headers.get("proxy-status") ?? "") || !/invalid_token/.test(res.headers.get("www-authenticate") ?? "");
}

export type Where = "page" | "action" | "api";
/** Who is asking the API: a page being drawn, a server action, or a route handler. */
export function whereFrom(headers: Pick<Headers, "get">): Where {
  if (headers.get("next-action")) return "action";
  return /^\/(api|auth)\//.test(headers.get(PATH_HEADER) ?? "") ? "api" : "page";
}

/** The refusal as the repositories read it: NOT_AUTHENTICATED with its reason, whatever the body was. */
export const closedAnswer = (where: Where, next: string): Response =>
  Response.json({ code: "PT401", message: "NOT_AUTHENTICATED", hint: null, details: JSON.stringify({ reason: CLOSED_REASON, where, next }) }, { status: 401 });

type Refused = { details?: string | null; detail?: unknown };
function detailOf(e: Refused | null | undefined): { reason?: unknown; where?: unknown; next?: unknown } | null {
  let d: unknown = e?.detail ?? e?.details;
  if (typeof d === "string") {
    try { d = JSON.parse(d); } catch { return null; }
  }
  return d && typeof d === "object" ? d : null;
}
/** Was it refused because this device's session was closed? (a PostgREST error or an ActionResult) */
export const isClosed = (e: object | null | undefined): boolean => detailOf(e as Refused | null | undefined)?.reason === CLOSED_REASON;
/** The way out, for a page being drawn; null for an action or a route handler: what was typed stays on the page that asked (closed-watch.ts). */
export function closedExit(e: Refused | null | undefined): string | null {
  const d = detailOf(e);
  return d?.reason === CLOSED_REASON && d.where === "page" ? closedHref(typeof d.next === "string" ? d.next : "/") : null;
}
