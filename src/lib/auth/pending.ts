// The address (and landing path) waiting for its confirmation email, kept in sessionStorage so it never travels in a URL
// (request logs, history). Written at sign-up and by the sign-in "resend" link; read by /check-email.

export const PENDING_KEY = "mizan:pending-confirmation";
export type Pending = { email: string; next: string };

export function writePending(p: Pending): void {
  try {
    sessionStorage.setItem(PENDING_KEY, JSON.stringify(p));
  } catch {
    // Storage blocked: /check-email falls back to asking for the address.
  }
}

/** Raw snapshot for useSyncExternalStore (a string compares by value, so it is stable between renders). */
export function readPendingRaw(): string | null {
  try {
    return sessionStorage.getItem(PENDING_KEY);
  } catch {
    return null;
  }
}

export function parsePending(raw: string | null): Pending | null {
  if (!raw) return null;
  try {
    const v = JSON.parse(raw) as Partial<Pending>;
    return typeof v.email === "string" && v.email !== "" ? { email: v.email.slice(0, 254), next: typeof v.next === "string" ? v.next : "/" } : null;
  } catch {
    return null;
  }
}
