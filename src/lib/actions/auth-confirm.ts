import { safeNext } from "./safe-next";

/** Email OTP types the /auth/confirm link may carry (Supabase `verifyOtp` with a token hash). */
export const OTP_TYPES = ["signup", "email", "recovery", "email_change", "invite", "magiclink"] as const;
export type OtpType = (typeof OTP_TYPES)[number];

export function parseOtpType(value: string | null | undefined): OtpType | null {
  return (OTP_TYPES as readonly string[]).includes(value ?? "") ? (value as OtpType) : null;
}

/**
 * `next` of an emailed link: a relative path, or an ABSOLUTE URL of this same origin (Supabase fills the template's
 * {{ .RedirectTo }} with the `emailRedirectTo` the browser asked for). Reduced to path + search and run through
 * safeNext; another host, a look-alike host, userinfo, another scheme or an encoded slash all become `fallback`.
 */
export function normalizeNext(next: string | null | undefined, origin: string, fallback = "/"): string {
  if (!next) return fallback;
  if (next.startsWith("/")) return safeNext(next, fallback);
  try {
    const url = new URL(next);
    if (url.origin !== new URL(origin).origin || url.username || url.password) return fallback;
    return safeNext(url.pathname + url.search, fallback);
  } catch {
    return fallback;
  }
}

/** Where a verified link lands: recovery always goes to the reset form; everything else to the normalized `next`. */
export function confirmTarget(type: OtpType, next: string | null | undefined, origin: string): string {
  return type === "recovery" ? "/reset-password" : normalizeNext(next, origin);
}

export const INVITE_PATH = "/invite";

/**
 * Sign-up / resend `emailRedirectTo`: `<origin><safe next path>`. The template appends it as `next={{ .RedirectTo }}`
 * unencoded, so a path carrying `&` or `#` would corrupt the link and falls back to onboarding.
 */
export function signupRedirectUrl(origin: string, next: string | null | undefined): string {
  const path = safeNext(next, "/onboarding");
  // «/invite» is the mark of a code asked for on the invitation page (T010): its e-mail has a code and no link, and /check-email has nowhere to type it.
  // An ordinary sign-up that would land there goes to /onboarding, which offers him his invitations.
  if (path.split(/[?#]/)[0].replace(/\/+$/, "") === INVITE_PATH) return `${origin}/onboarding`;
  return `${origin}${path === "/" || /[&#]/.test(path) ? "/onboarding" : path}`;
}

/** `<origin>/auth/confirm?type=recovery&next=/reset-password`: the password-recovery redirect. */
export function recoveryRedirectUrl(origin: string): string {
  return `${origin}/auth/confirm?type=recovery&next=${encodeURIComponent("/reset-password")}`;
}
