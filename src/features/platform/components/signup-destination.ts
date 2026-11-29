/**
 * Where the browser goes after sign-up. A session (confirmation off: local/CI) goes straight on, to onboarding
 * unless the visitor came with a safe `next`; no session (confirmation on) goes to /check-email, which reads the
 * pending address from sessionStorage (never from the URL).
 * `next` is already safeNext-validated by the page; "/" means "no explicit target".
 */
export function signupDestination(signedIn: boolean, next: string): string {
  if (signedIn) return next === "/" ? "/onboarding" : next;
  return "/check-email";
}
