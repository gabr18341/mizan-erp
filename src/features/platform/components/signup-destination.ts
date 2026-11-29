/**
 * Where the browser goes after sign-up. A session (confirmation off: local/CI) goes straight on, to onboarding
 * unless the visitor came with a safe `next`; no session (confirmation on) goes to /check-email.
 * `next` is already safeNext-validated by the page; "/" means "no explicit target".
 */
export function signupDestination(signedIn: boolean, email: string, next: string): string {
  if (signedIn) return next === "/" ? "/onboarding" : next;
  const params = new URLSearchParams({ email });
  if (next !== "/") params.set("next", next);
  return `/check-email?${params.toString()}`;
}
