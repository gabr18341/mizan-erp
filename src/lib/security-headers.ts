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

/** Invite links carry a secret token in the path: never send it onward in a Referer header. */
export const INVITE_HEADERS: Header[] = [{ key: "Referrer-Policy", value: "no-referrer" }];

/** Order matters: for the same key the later entry wins, so the /invite rule overrides the global Referrer-Policy. */
export function securityHeaders(): { source: string; headers: Header[] }[] {
  return [
    { source: "/:path*", headers: SECURITY_HEADERS },
    { source: "/invite/:path*", headers: INVITE_HEADERS },
  ];
}
