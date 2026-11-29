import { safeNext } from "./safe-next";

/** Email OTP types the /auth/confirm link may carry (Supabase `verifyOtp` with a token hash). */
export const OTP_TYPES = ["signup", "email", "recovery", "email_change", "invite", "magiclink"] as const;
export type OtpType = (typeof OTP_TYPES)[number];

export function parseOtpType(value: string | null | undefined): OtpType | null {
  return (OTP_TYPES as readonly string[]).includes(value ?? "") ? (value as OtpType) : null;
}

/** Where a verified link lands: recovery always goes to the reset form; everything else to the safe `next`. */
export function confirmTarget(type: OtpType, next: string | null | undefined): string {
  return type === "recovery" ? "/reset-password" : safeNext(next);
}

/** `<origin>/auth/confirm?next=<safe next>`: the sign-up / resend redirect. Default landing is onboarding. */
export function signupRedirectUrl(origin: string, next: string | null | undefined): string {
  const target = safeNext(next, "/onboarding");
  return `${origin}/auth/confirm?next=${encodeURIComponent(target === "/" ? "/onboarding" : target)}`;
}

/** `<origin>/auth/confirm?type=recovery&next=/reset-password`: the password-recovery redirect. */
export function recoveryRedirectUrl(origin: string): string {
  return `${origin}/auth/confirm?type=recovery&next=${encodeURIComponent("/reset-password")}`;
}
