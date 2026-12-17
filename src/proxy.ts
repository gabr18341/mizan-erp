import { createServerClient } from "@supabase/ssr";
import type { CookieOptions } from "@supabase/ssr";
import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { safeNext } from "@/lib/actions/safe-next";
import { designPreviewBlocked } from "@/lib/design-preview";
import { needsChallenge, twoStepHref } from "@/lib/actions/two-step";
import type { Database } from "@/types/database";

// Next 16 "proxy" (formerly middleware): refreshes the Supabase session cookies and redirects
// signed-out visitors to /login. Optimistic only: authorization lives in the database (RPCs + RLS).
//  - /auth/verify + /auth/confirm: emailed links arrive signed out; the page asks for one click, the POST handler verifies
//    the token hash and sets the session.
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
  /^\/auth\/(confirm|verify)(\/|$)/,
  /^\/invite\//,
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
  let response = NextResponse.next({ request });
  // Cookies and no-cache headers @supabase/ssr hands to setAll when it rotates the session.
  let rotated: { name: string; value: string; options?: CookieOptions }[] = [];
  let noCache: Record<string, string> = {};

  // Auth responses must never be cached by a CDN (one user's session could leak to another).
  const applySession = (res: NextResponse) => {
    rotated.forEach(({ name, value, options }) => res.cookies.set(name, value, options));
    Object.entries(noCache).forEach(([k, v]) => res.headers.set(k, v));
    return res;
  };

  const supabase = createServerClient<Database>(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
    {
      cookies: {
        getAll: () => request.cookies.getAll(),
        setAll: (toSet, headers) => {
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
  const { data } = await supabase.auth.getClaims();
  const { pathname } = request.nextUrl;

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
    url.search = next && next !== "/" ? `?next=${encodeURIComponent(next)}` : "";
    return applySession(NextResponse.redirect(url));
  }
  // T005 Task 13b: a password-only session (aal1) of an account with a verified authenticator answers the code before any page. The
  // cheap test first (claims only); the account's factors then come from the session cookie, without a network round trip.
  if (data?.claims) {
    const base = { method: request.method, pathname, aal: data.claims.aal, isPublic: PUBLIC.some((re) => re.test(pathname)) };
    if (needsChallenge({ ...base, nextLevel: "aal2" })) {
      const { data: level } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
      if (needsChallenge({ ...base, nextLevel: level?.nextLevel })) {
        const url = request.nextUrl.clone();
        const target = new URL(twoStepHref(safeNext(pathname + request.nextUrl.search, "/")), url);
        url.pathname = target.pathname;
        url.search = target.search;
        return applySession(NextResponse.redirect(url));
      }
    }
  }
  return response;
}

// robots.txt is excluded so crawlers read the Disallow without a session round trip or a /login redirect.
export const config = {
  matcher: ["/((?!_next/static|_next/image|favicon.ico|robots\\.txt$|.*\\.(?:svg|png|jpg|jpeg|gif|webp|ico)$).*)"],
};
