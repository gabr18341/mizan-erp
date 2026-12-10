// The round trip (nav round, principle 2): a page that sends the user away to fix a prerequisite passes where he was in `?return=`, and
// the fixing page sends him back there when the work is done. Pure, safe on the server and in the browser. Shared by every "fix it
// there" link (customer phone, credit limit, and the later fix-link helper of the error messages).
import { safeNext } from "@/lib/actions/safe-next";

export const RETURN_PARAM = "return";

/**
 * The `return` value as a path to send the user back to, or null. Only a same-origin relative path inside the SAME company
 * (`/<companyId>` or below it) is kept: never an open redirect (safeNext), never another company's page. Accepts the raw search
 * value (a string, a list of which the first is read, or nothing).
 */
export function safeReturnPath(raw: string | string[] | null | undefined, companyId: string): string | null {
  const v = Array.isArray(raw) ? raw[0] : raw;
  if (!v || !companyId) return null;
  const path = safeNext(v, "");
  if (!path) return null;
  const pathname = path.split("?")[0];
  return pathname === `/${companyId}` || pathname.startsWith(`/${companyId}/`) ? path : null;
}

/**
 * `href` with `return=<back>` (and any `extra` query values) added; the other values of `href` are kept. No `back`: `href` with the
 * extras only. The caller builds `back` from the page the user is on (its path and the query worth keeping, e.g. the branch).
 */
export function withReturn(href: string, back: string | null | undefined, extra: Record<string, string> = {}): string {
  const hash = href.indexOf("#");
  const base = hash < 0 ? href : href.slice(0, hash);
  const fragment = hash < 0 ? "" : href.slice(hash);
  const q = base.indexOf("?");
  const path = q < 0 ? base : base.slice(0, q);
  const sp = new URLSearchParams(q < 0 ? "" : base.slice(q + 1));
  for (const [k, v] of Object.entries(extra)) sp.set(k, v);
  if (back) sp.set(RETURN_PARAM, back);
  const search = sp.toString();
  return `${path}${search ? `?${search}` : ""}${fragment}`;
}

/**
 * `href` with the `return` of the current page's query kept (a page opened by a fix link that moves on after its action, e.g. a new
 * voucher to its own page: the way back is still offered there). Called in an event handler with `window.location.search`.
 */
export function carryReturn(href: string, search: string): string {
  const back = new URLSearchParams(search).get(RETURN_PARAM);
  return back ? withReturn(href, back) : href;
}
