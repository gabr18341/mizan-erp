// Response headers for every route (next.config.ts headers()). Kept in one plain module so a unit test can assert them.
//
// Content-Security-Policy (T005 Task 13b, part B). The ENFORCED policy stays `frame-ancestors 'none'` (no framing, with X-Frame-Options).
// The full policy ships as Content-Security-Policy-Report-Only: the browser reports (console, and the e2e spec csp.spec.ts listens for
// `securitypolicyviolation`) and blocks nothing. Why not enforced with nonces: the app runs with cacheComponents (Partial Prerendering);
// Next's CSP guide says a nonce needs every page rendered per request and that PPR is incompatible with nonce-based CSP (the static
// shell's scripts cannot carry the nonce). Without nonces, Next's inline bootstrap scripts need 'unsafe-inline' in script-src, so the
// policy below is the allowlist that CAN be enforced later as is; docs/ops/security.md says when and how (after CI and production
// show no report). Camera, microphone and geolocation stay off: nothing in the app asks for them (barcode scanners type like a keyboard;
// a receipt image is a file input).

type Header = { key: string; value: string };

/** HSTS: two years, subdomains of the app's host too (no `preload`: that is a separate, hard-to-undo decision of the owner). */
export const HSTS = "max-age=63072000; includeSubDomains";

export const SECURITY_HEADERS: Header[] = [
  { key: "Content-Security-Policy", value: "frame-ancestors 'none'" },
  { key: "X-Frame-Options", value: "DENY" },
  { key: "X-Content-Type-Options", value: "nosniff" },
  { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
  { key: "Permissions-Policy", value: "camera=(), microphone=(), geolocation=()" },
  { key: "Strict-Transport-Security", value: HSTS },
];

type CspEnv = { NEXT_PUBLIC_SUPABASE_URL?: string; NODE_ENV?: string; VERCEL_ENV?: string };

/** Cloudflare Turnstile (auth pages): its script and its challenge iframe. */
const TURNSTILE = "https://challenges.cloudflare.com";
/** The Vercel toolbar, on preview deployments only (Vercel's documented sources). */
const VERCEL_LIVE = "https://vercel.live";

/**
 * The full policy (report-only today). Sources: the app itself; the Supabase project (REST, Auth, Storage signed URLs of logos and
 * receipt images, and its websocket); blob: and data: images (receipt previews, the two-step QR); Turnstile; the service worker
 * (/serwist/sw.js, same origin); Next's inline bootstrap ('unsafe-inline', see the header comment). Development adds 'unsafe-eval'
 * (React's dev tooling) and ws: (hot reload).
 */
export function contentSecurityPolicy(env: CspEnv = process.env): string {
  const dev = env.NODE_ENV === "development";
  const preview = env.VERCEL_ENV === "preview";
  let supabase: string[] = [];
  try {
    const u = env.NEXT_PUBLIC_SUPABASE_URL ? new URL(env.NEXT_PUBLIC_SUPABASE_URL) : null;
    if (u) supabase = [u.origin, `${u.protocol === "http:" ? "ws:" : "wss:"}//${u.host}`];
  } catch {
    supabase = [];
  }
  const src = (...xs: (string | false)[]) => xs.filter(Boolean).join(" ");
  const directives: [string, string][] = [
    ["default-src", "'self'"],
    ["script-src", src("'self'", "'unsafe-inline'", dev && "'unsafe-eval'", TURNSTILE, preview && VERCEL_LIVE)],
    ["style-src", src("'self'", "'unsafe-inline'", preview && VERCEL_LIVE)],
    ["img-src", src("'self'", "blob:", "data:", supabase[0] ?? false, preview && VERCEL_LIVE, preview && "https://vercel.com")],
    ["font-src", src("'self'", "data:", preview && VERCEL_LIVE)],
    ["connect-src", src("'self'", ...supabase, TURNSTILE, dev && "ws:", preview && VERCEL_LIVE, preview && "wss://ws-us3.pusher.com")],
    ["frame-src", src(TURNSTILE, preview && VERCEL_LIVE)],
    ["worker-src", "'self'"],
    ["manifest-src", "'self'"],
    ["media-src", src("'self'", "blob:")],
    ["object-src", "'none'"],
    ["base-uri", "'self'"],
    ["form-action", "'self'"],
    ["frame-ancestors", "'none'"],
  ];
  return directives.map(([k, v]) => `${k} ${v}`).join("; ");
}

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
export function securityHeaders(env: CspEnv = process.env): { source: string; headers: Header[] }[] {
  return [
    { source: "/:path*", headers: [...SECURITY_HEADERS, { key: "Content-Security-Policy-Report-Only", value: contentSecurityPolicy(env) }] },
    { source: "/invite/:path*", headers: INVITE_HEADERS },
    { source: "/share/:path*", headers: SHARE_HEADERS },
    { source: "/serwist/:path*", headers: SERVICE_WORKER_HEADERS },
    ...AUTH_LINK_SOURCES.map((source) => ({ source, headers: INVITE_HEADERS })),
  ];
}
