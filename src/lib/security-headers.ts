// Response headers for every route (next.config.ts headers()). Kept in one plain module so a unit test can assert them.
// Only `frame-ancestors` is set from the CSP family: a full Content-Security-Policy is a separate piece of work.

type Header = { key: string; value: string };

export const SECURITY_HEADERS: Header[] = [
  { key: "Content-Security-Policy", value: "frame-ancestors 'none'" },
  { key: "X-Frame-Options", value: "DENY" },
  { key: "X-Content-Type-Options", value: "nosniff" },
  { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
  { key: "Permissions-Policy", value: "camera=(), microphone=(), geolocation=()" },
];

/**
 * Invite links carry a secret token in the path, and /auth/* pages a one-time token in the query: neither may go
 * onward in a Referer header. `same-origin` sends no referrer to other sites, but unlike `no-referrer` it keeps a real
 * `Origin` on same-origin POSTs. Under `no-referrer` a form POST (the /auth/verify button) and Next Server Actions
 * (invite accept) send `Origin: null`, which their same-origin checks refuse. Never use `no-referrer` on a route that POSTs.
 */
export const INVITE_HEADERS: Header[] = [{ key: "Referrer-Policy", value: "same-origin" }];

/**
 * Public share links (/share/[token], WhatsApp): the token in the path is the whole secret. The page only reads (no form, no Server
 * Action), so `no-referrer` is safe here and sends nothing onward; search engines must not index a customer's invoice.
 */
export const SHARE_HEADERS: Header[] = [
  { key: "Referrer-Policy", value: "no-referrer" },
  { key: "X-Robots-Tag", value: "noindex, nofollow, noarchive" },
];

/**
 * The POS service worker is the static public/serwist/sw.js (scripts/build-sw.mjs) and is registered with scope /pos/,
 * outside its own folder: the browser refuses that scope unless the script is served with Service-Worker-Allowed.
 * "/" is what the former Serwist route sent.
 */
export const SERVICE_WORKER_HEADERS: Header[] = [{ key: "Service-Worker-Allowed", value: "/" }];

/** Emailed-link pages: see INVITE_HEADERS. */
const AUTH_LINK_SOURCES = ["/auth/:path*"];

/** Order matters: for the same key the later entry wins, so the /invite rule overrides the global Referrer-Policy. */
export function securityHeaders(): { source: string; headers: Header[] }[] {
  return [
    { source: "/:path*", headers: SECURITY_HEADERS },
    { source: "/invite/:path*", headers: INVITE_HEADERS },
    { source: "/share/:path*", headers: SHARE_HEADERS },
    { source: "/serwist/:path*", headers: SERVICE_WORKER_HEADERS },
    ...AUTH_LINK_SOURCES.map((source) => ({ source, headers: INVITE_HEADERS })),
  ];
}
