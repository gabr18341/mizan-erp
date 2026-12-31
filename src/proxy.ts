import { combineChunks, createServerClient, stringFromBase64URL } from "@supabase/ssr";
import type { CookieOptions } from "@supabase/ssr";
import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { oldInviteTarget } from "@/lib/actions/invite-link";
import { safeNext } from "@/lib/actions/safe-next";
import { designPreviewBlocked } from "@/lib/design-preview";
import { authSilent, CLOSED_COOKIE, CLOSED_HEADER, closedHref, isAuthCookie, PATH_HEADER, renewalBusy } from "@/lib/actions/closed-session";
import { needsChallenge, twoStepHref } from "@/lib/actions/two-step";
import type { Database } from "@/types/database";

// Next 16 "proxy" (formerly middleware): refreshes the Supabase session cookies and redirects
// signed-out visitors to /login. Optimistic only: authorization lives in the database (RPCs + RLS).
//  - /auth/verify + /auth/confirm: emailed links arrive signed out; the page asks for one click, the POST handler verifies
//    the token hash and sets the session.
//  - /auth/closed (T010): clears what is left of a session that was closed elsewhere, and only of such a one.
//  - /forgot-password, /check-email: reachable without a session by design.
//  - /reset-password: needs the RECOVERY session /auth/confirm just created. The page checks the `amr` claim
//    server-side; it stays public so a visitor without one is sent to /forgot-password (the useful place) rather than
//    by this proxy to /login.
const PUBLIC = [
  /^\/login(\/|$)/,
  /^\/signup(\/|$)/,
  /^\/forgot-password(\/|$)/,
  /^\/reset-password(\/|$)/,
  /^\/check-email(\/|$)/,
  /^\/auth\/(confirm|verify|closed)(\/|$)/,
  /^\/invite(\/|$)/,
  /^\/share\//,
  /^\/design(\/|$)/,
  // the POS service worker script (no data; it must load for an expired session too)
  /^\/serwist\//,
];

export async function proxy(request: NextRequest) {
  // Launch guard: /design previews hold fabricated data; MIZAN_DESIGN_PREVIEW on a production deployment must not expose them.
  if (/^\/design(\/|$)/.test(request.nextUrl.pathname) && designPreviewBlocked(process.env)) {
    return new NextResponse(null, { status: 404 });
  }
  // T010: a link of the earlier shape, /invite/<token>, moves its secret behind «#» before anything else sees it (no session read, no page, no
  // log of ours); the browser keeps that part to itself from here on. No store: the answer names the token.
  const invite = oldInviteTarget(request.nextUrl.pathname);
  if (invite !== null) {
    return new NextResponse(null, { status: 307, headers: { Location: new URL(invite, request.url).toString(), "Cache-Control": "private, no-store", "Referrer-Policy": "no-referrer" } });
  }
  // T010: the page this request belongs to, for the server's reads (closed-session.ts); whatever the browser sent under this name is replaced
  request.headers.set(PATH_HEADER, safeNext(request.nextUrl.pathname + request.nextUrl.search));
  const hadSession = request.cookies.getAll().some((c) => isAuthCookie(c.name));
  let response = NextResponse.next({ request });
  // Cookies and no-cache headers @supabase/ssr hands to setAll when it rotates the session.
  let rotated: { name: string; value: string; options?: CookieOptions }[] = [];
  let noCache: Record<string, string> = {};

  // Auth responses must never be cached by a CDN (one user's session could leak to another).
  let ended = false;
  const applySession = (res: NextResponse) => {
    // several requests of one page run beside each other, and the first answer already takes the dead session's cookies away: the mark lets the next one still say why
    if (ended) res.cookies.set(CLOSED_COOKIE, "1", { httpOnly: true, sameSite: "lax", path: "/", maxAge: 600 });
    rotated.forEach(({ name, value, options }) => res.cookies.set(name, value, options));
    Object.entries(noCache).forEach(([k, v]) => res.headers.set(k, v));
    return res;
  };

  let busy = false;
  const supabase = createServerClient<Database>(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
    {
      global: { fetch: async (input: RequestInfo | URL, init?: RequestInit) => { const res = await fetch(input, init); busy ||= renewalBusy(input, res); return res; } },
      cookies: {
        getAll: () => request.cookies.getAll(),
        setAll: (toSet, headers) => {
          if (busy) return;
          rotated = [...rotated, ...toSet];
          noCache = { ...noCache, ...headers };
          toSet.forEach(({ name, value }) => request.cookies.set(name, value));
          response = NextResponse.next({ request });
          applySession(response);
        },
      },
    },
  );

  // getClaims validates the JWT and refreshes an expired session (writing cookies via setAll).
  const { data, error } = await supabase.auth.getClaims();
  const { pathname } = request.nextUrl;
  // T010: the browser brought a session and it is over. Not when Supabase Auth did not answer: nobody knows then
  ended = !data?.claims && hadSession && !authSilent(error);

  if (!data?.claims && !PUBLIC.some((re) => re.test(pathname))) {
    // Route Handlers get a JSON auth error (a fetch would otherwise follow the redirect and parse HTML).
    if (pathname === "/api" || pathname.startsWith("/api/")) {
      return applySession(
        NextResponse.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401 }),
      );
    }
    const url = request.nextUrl.clone();
    url.pathname = "/login";
    // Keep where the visitor was going; safeNext allows same-origin relative paths only (no open redirect).
    const next = safeNext(pathname + request.nextUrl.search, "");
    const search = new URLSearchParams({ ...(ended || (!hadSession && request.cookies.has(CLOSED_COOKIE)) ? { closed: "1" } : {}), ...(next && next !== "/" ? { next } : {}) });
    url.search = search.size > 0 ? `?${search}` : "";
    // T010: a form that was pressed stays with what was typed in it: its action runs (and refuses: nobody is signed in) and the answer says why (closed-watch.ts). A
    // redirect would throw the page away. Not the till: it asks /api/pos/session and says it itself (terminal.ts)
    if (request.method === "POST" && request.headers.has("next-action") && !pathname.startsWith("/pos/")) {
      // Supabase Auth did not answer: nobody knows whether the session is over, so nothing says that it is, and the database judges the token as it came
      if (hadSession && !ended) return applySession(response);
      // PX-1: the answer writes no cookie, neither the cleared session nor the mark: Next draws the page again when the proxy hands an action a cookie, signed out, and the
      // form is gone. The dead session leaves the browser with its next request that is no press (the dialog sends one at once: ClosedSessionDialog.tsx). The action never
      // receives it, whatever the refusal was
      for (const { name } of request.cookies.getAll()) if (isAuthCookie(name)) request.cookies.delete(name);
      const stay = NextResponse.next({ request });
      Object.entries(noCache).forEach(([k, v]) => stay.headers.set(k, v));
      stay.headers.set(CLOSED_HEADER, "1");
      return stay;
    }
    return applySession(NextResponse.redirect(url));
  }
  // the sentence is on his screen: said once (a page fetched ahead of a click is on nobody's screen)
  if (pathname === "/login" && request.nextUrl.searchParams.has("closed") && request.headers.get("sec-fetch-dest") === "document") {
    ended = false;
    response.cookies.delete(CLOSED_COOKIE);
    return response;
  }
  // T010: a route handler heard from the API that this session was closed elsewhere. /auth/closed asks once more before it clears anything
  if (data?.claims && request.method === "GET" && request.cookies.has(CLOSED_COOKIE) && !PUBLIC.some((re) => re.test(pathname)) && !pathname.startsWith("/api/")) {
    return applySession(NextResponse.redirect(new URL(closedHref(pathname + request.nextUrl.search), request.url)));
  }
  // T005 Task 13b: a password-only session (aal1) of an account with a verified authenticator answers the code before any page. The
  // cheap test first (claims only); the account's factors then come from the session cookie (no network round trip, and not through
  // getSession's user, which logs an "insecure" warning on the server: cookieSessionHasVerifiedFactor below). It only decides this redirect.
  if (data?.claims) {
    const base = { method: request.method, pathname, aal: data.claims.aal, isPublic: PUBLIC.some((re) => re.test(pathname)) };
    if (needsChallenge({ ...base, nextLevel: "aal2" })) {
      const hasFactor = await cookieSessionHasVerifiedFactor(request.cookies.getAll(), process.env.NEXT_PUBLIC_SUPABASE_URL);
      if (needsChallenge({ ...base, nextLevel: hasFactor ? "aal2" : "aal1" })) {
        const url = request.nextUrl.clone();
        const target = new URL(twoStepHref(safeNext(pathname + request.nextUrl.search, "/")), url);
        url.pathname = target.pathname;
        url.search = target.search;
        return applySession(NextResponse.redirect(url));
      }
    }
  }
  return ended ? applySession(response) : response;
}

/**
 * Does the session cookie say this account has a verified authenticator? (T005 Task 13b, fix round 1, item 5.)
 *
 * Why not `auth.mfa.getAuthenticatorAssuranceLevel()` in the proxy: on the server it reads `session.user.factors` from getSession(),
 * and auth-js wraps that user in a proxy that console.warns «Using the user object as returned from supabase.auth.getSession() … could
 * be insecure» unless getUser() ran first. getClaims() does not lift it (it verifies the JWT locally with an asymmetric key, or calls
 * getUser(jwt), which returns before setting the flag), so every aal1 page request logged it. Calling getUser() instead costs a round
 * trip to Supabase Auth on every page request of every member without two-step.
 *
 * So the session cookie written by @supabase/ssr is read directly (its own chunk and base64url helpers, the storage key supabase-js
 * derives: `sb-<first label of the project host>-auth-token`). The value is NOT trusted for any authorization: it only decides whether
 * the proxy sends an aal1 page request to /two-step. A tampered cookie can at most skip that redirect, which the user could also skip by
 * calling the API directly; platform admins are refused below aal2 by the database (migration 20270120000013).
 */
async function cookieSessionHasVerifiedFactor(cookies: { name: string; value: string }[], supabaseUrl: string | undefined): Promise<boolean> {
  let key: string;
  try {
    key = `sb-${new URL(supabaseUrl ?? "").hostname.split(".")[0]}-auth-token`;
  } catch {
    return false;
  }
  const byName = new Map(cookies.map((c) => [c.name, c.value]));
  try {
    const raw = await combineChunks(key, (name) => byName.get(name));
    if (!raw) return false;
    const json = raw.startsWith("base64-") ? stringFromBase64URL(raw.slice("base64-".length)) : raw;
    const factors = (JSON.parse(json) as { user?: { factors?: { status?: string }[] } })?.user?.factors;
    return Array.isArray(factors) && factors.some((f) => f?.status === "verified");
  } catch {
    return false;
  }
}

// robots.txt is excluded so crawlers read the Disallow without a session round trip or a /login redirect.
export const config = {
  matcher: ["/((?!_next/static|_next/image|favicon.ico|robots\\.txt$|.*\\.(?:svg|png|jpg|jpeg|gif|webp|ico)$).*)"],
};
