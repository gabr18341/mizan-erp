export const RESEND_COOLDOWN_SECONDS = 60;

/** sessionStorage key holding when the confirmation email was last sent to this address (epoch ms). */
export const resendStorageKey = (email: string) => `mizan:resend:${email.trim().toLowerCase()}`;

/** Whole seconds left before another resend is allowed (0 = allowed now). Clock moving backwards never extends it past the total. */
export function cooldownRemaining(
  lastSentAt: number | null,
  now: number,
  total: number = RESEND_COOLDOWN_SECONDS,
): number {
  if (lastSentAt === null || !Number.isFinite(lastSentAt)) return 0;
  const elapsed = Math.max(0, now - lastSentAt) / 1000;
  return Math.min(total, Math.max(0, Math.ceil(total - elapsed)));
}

/** Records "an email was just sent" (called at sign-up and after each resend). Safe when storage is unavailable. */
export function markResendSent(email: string, now: number = Date.now()): void {
  try {
    sessionStorage.setItem(resendStorageKey(email), String(now));
  } catch {
    // Private mode or blocked storage: the server-side limit still applies.
  }
}

export function readResendSentAt(email: string): number | null {
  try {
    const raw = sessionStorage.getItem(resendStorageKey(email));
    return raw === null ? null : Number(raw);
  } catch {
    return null;
  }
}
