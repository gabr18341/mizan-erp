/**
 * Recovery gate for /reset-password. This is a UX gate, not the security boundary: the security comes from the facts that
 * only the owner of the mailbox can obtain a fresh `otp` session (the one-time link), and that Supabase's "Secure password
 * change" makes any older session re-authenticate before it may change the password.
 *
 * GoTrue gives the session made by verifying a recovery link `amr = [{ method: "otp" }]` (measured on the local stack, not
 * "recovery"). An `otp` entry alone would also match other emailed links, so the gate needs both:
 *  (a) a fresh `otp`/`recovery` amr entry in the server-validated claims, and
 *  (b) the httpOnly cookie below, which /auth/confirm sets only after a successful type=recovery verify and which must
 *      equal this session's `session_id` claim (so it cannot be reused with another session).
 * Password sign-ins (`password`) never pass.
 */
export const RECOVERY_COOKIE = "mz_recovery";
export const RECOVERY_COOKIE_PATH = "/reset-password";
/** A recovery session is only good for this long after the emailed link was verified (cookie Max-Age and amr age). */
export const RECOVERY_MAX_AGE_SECONDS = 15 * 60;

type Amr = ReadonlyArray<{ method?: string; timestamp?: number } | string> | undefined;
const METHODS = new Set(["otp", "recovery"]);

/**
 * Does the JWT's `amr` claim show a fresh `otp`/`recovery` sign-in? Detailed entries carry a timestamp that must be
 * recent; the RFC 8176 string form has none, so presence is accepted.
 */
export function isRecoverySession(amr: Amr, nowSeconds: number, maxAge: number = RECOVERY_MAX_AGE_SECONDS): boolean {
  if (!Array.isArray(amr)) return false;
  return amr.some((e) => {
    if (typeof e === "string") return METHODS.has(e);
    if (!e?.method || !METHODS.has(e.method)) return false;
    return typeof e.timestamp === "number" && nowSeconds - e.timestamp <= maxAge && e.timestamp <= nowSeconds + 60;
  });
}

/** Both conditions: fresh otp/recovery amr AND the recovery cookie bound to this session's `session_id`. */
export function recoveryGate(input: {
  amr: Amr;
  sessionId: string | undefined;
  cookie: string | undefined;
  nowSeconds: number;
}): boolean {
  const { amr, sessionId, cookie, nowSeconds } = input;
  return Boolean(sessionId) && Boolean(cookie) && cookie === sessionId && isRecoverySession(amr, nowSeconds);
}
