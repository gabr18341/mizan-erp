// Pure rules of the invite page (/invite/[token]), kept free of any client so a unit test can read them.

/** The invite's own path; the token is a secret and only ever goes into this path and the login/signup `next`. */
export function invitePath(token: string): string {
  return `/invite/${token}`;
}

/** Sign-in that comes back to this invite: used by the signed-out buttons and by «ادخل بحساب آخر» after sign-out. */
export function inviteLoginHref(token: string): string {
  return `/login?next=${encodeURIComponent(invitePath(token))}`;
}

/** Sign-up that comes back to this invite. */
export function inviteSignupHref(token: string): string {
  return `/signup?next=${encodeURIComponent(invitePath(token))}`;
}

/**
 * The banner for a refused accept. member_accept_invite answers the same NOT_FOUND for an unknown, expired, used or
 * another-email token (no oracle), so the text names the likeliest cause first: a browser signed in to another account.
 */
export function isNoOpenInvite(code: string | undefined): boolean {
  return code === "NOT_FOUND";
}
