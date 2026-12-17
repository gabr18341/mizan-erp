// Two-step verification (TOTP, Supabase Auth MFA; T005 Task 13b). Pure rules shared by src/proxy.ts and the /two-step page, kept free of
// any client so a unit test can read them. Platform admins MUST use it (the admin_* RPCs answer MFA_REQUIRED below aal2); a company
// member may turn it on from «التحقق بخطوتين» in his own settings, and then every sign-in completes the code before the app opens.

/** The page that asks for the code (or, for a platform admin without a factor, sets one up). */
export const TWO_STEP_PATH = "/two-step";

/** "aal1" | "aal2" from GoTrue (typed as a string there); null or absent: no level. */
export type Aal = string | null | undefined;

/**
 * The proxy's gate: a page request of a password-only session (aal1) whose account has a verified factor (nextLevel aal2) goes to the
 * challenge first. Only page GETs: a Route Handler (/api/*, the till's bootstrap and sync), a Server Action (POST) and the public pages
 * are left alone, so the till keeps syncing and a form never gets an HTML redirect back. `nextLevel` comes from the session cookie
 * (no network round trip); the database, not this gate, is what protects the admin RPCs.
 */
export function needsChallenge(r: { method: string; pathname: string; aal: Aal; nextLevel: Aal; isPublic: boolean }): boolean {
  if (r.method !== "GET" && r.method !== "HEAD") return false;
  if (r.isPublic || r.pathname === TWO_STEP_PATH || r.pathname.startsWith(`${TWO_STEP_PATH}/`)) return false;
  if (r.pathname === "/api" || r.pathname.startsWith("/api/")) return false;
  return r.aal !== "aal2" && r.nextLevel === "aal2";
}

/** /two-step?next=<the page asked for> (a same-origin path; "/" is left out). */
export function twoStepHref(next: string): string {
  return next && next !== "/" && next !== TWO_STEP_PATH ? `${TWO_STEP_PATH}?next=${encodeURIComponent(next)}` : TWO_STEP_PATH;
}

/**
 * After the second step: on to `next` (a safeNext same-origin path) with a full document load that replaces /two-step in the history.
 * Not the client router: a page the proxy redirected here during a client navigation is cached by the router as «a redirect to
 * /two-step», so router.replace(next) would come straight back (final fix wave; e2e/two-step.spec.ts).
 */
export function leaveTwoStep(next: string, location: { replace(url: string): void }): void {
  leaveByDocument(next, location);
}

/**
 * A full document load to a same-origin path (anything else: "/"), replacing the current entry. Used where the session changes under
 * the page (after the code, after sign-out; final fix wave 2): the client router's cache may still hold a redirect of the old session
 * («/ → /two-step»), which a new document never carries.
 */
export function leaveByDocument(path: string, location: { replace(url: string): void }): void {
  location.replace(path.startsWith("/") && !path.startsWith("//") ? path : "/");
}

export type Factor = { id: string; factor_type: string; status: string };

/** What the /two-step page shows: the code of the verified authenticator, or the setup of a new one. */
export function twoStepMode(factors: Factor[]): { mode: "challenge"; factorId: string } | { mode: "enroll" } {
  const verified = factors.find((f) => f.factor_type === "totp" && f.status === "verified");
  return verified ? { mode: "challenge", factorId: verified.id } : { mode: "enroll" };
}

/** Unverified TOTP factors left by an abandoned setup: removed before a new one starts (GoTrue caps the enrolled factors). */
export function staleFactors(factors: Factor[]): string[] {
  return factors.filter((f) => f.factor_type === "totp" && f.status !== "verified").map((f) => f.id);
}

/** A code as typed: Arabic-Indic or Persian digits become ASCII, spaces go; anything but six digits is refused before the network. */
export function normalizeCode(raw: string): string | null {
  const ascii = raw.replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x0660)).replace(/[\u06f0-\u06f9]/g, (d) => String(d.charCodeAt(0) - 0x06f0));
  const code = ascii.replace(/\s+/g, "");
  return /^\d{6}$/.test(code) ? code : null;
}
