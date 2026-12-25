// The invitation's link (T010). The token is a secret that opens a company's door: it lives in the part of the address after `#`, which a browser
// never sends to a server and never puts in a Referer. The page reads it there and sends it in the body of a POST only.

/** What member_invite and member_invite_reissue issue: 32 random bytes in base64url. */
const TOKEN = /^[A-Za-z0-9_-]{43}$/;
export const isInviteToken = (v: unknown): v is string => typeof v === "string" && TOKEN.test(v);

/** `/invite#t=<token>` */
export const inviteHref = (token: string): string => `/invite#t=${token}`;
export const inviteUrl = (origin: string, token: string): string => `${origin}${inviteHref(token)}`;

/** The token at the start of a text, without what a chat or a full stop put after it; «» when it is cut or is no token. */
const leading = (s: string) => /^[A-Za-z0-9_-]{43}(?![A-Za-z0-9_-])/.exec(s)?.[0] ?? "";

/** The token of a page address, `#t=…`: «» for a link that was cut, null when there is no invitation in the address at all. */
export function tokenFromHash(hash: string): string | null {
  const m = /(?:^#|&)t=([^&]*)/.exec(hash);
  return m ? leading(m[1]) : null;
}

/**
 * Where a link of before T010 leads: `/invite/<token>` -> `/invite#t=<token>`. Anything else under /invite/ (a cut link) goes to the page without a
 * word of it: the page says the link is not right.
 */
export function oldInviteTarget(pathname: string): string | null {
  const m = /^\/invite\/([^/]*)\/?$/.exec(pathname);
  if (!m) return pathname.startsWith("/invite/") ? inviteHref("") : null;
  return inviteHref(leading(m[1]));
}
