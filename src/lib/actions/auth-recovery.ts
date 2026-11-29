/** A recovery session is only good for this long after the emailed link was verified. */
export const RECOVERY_MAX_AGE_SECONDS = 15 * 60;

type Amr = ReadonlyArray<{ method?: string; timestamp?: number } | string> | undefined;

/**
 * Does the JWT's `amr` claim (from the server-validated getClaims) show a fresh `recovery` sign-in?
 * Detailed entries carry a timestamp that must be recent; the RFC 8176 string form has none, so presence is accepted.
 */
export function isRecoverySession(amr: Amr, nowSeconds: number, maxAge: number = RECOVERY_MAX_AGE_SECONDS): boolean {
  if (!Array.isArray(amr)) return false;
  return amr.some((e) => {
    if (typeof e === "string") return e === "recovery";
    if (e?.method !== "recovery") return false;
    return typeof e.timestamp === "number" && nowSeconds - e.timestamp <= maxAge && e.timestamp <= nowSeconds + 60;
  });
}
