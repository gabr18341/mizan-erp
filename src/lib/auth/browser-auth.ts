import "client-only";
import { mapAuthError } from "@/lib/actions/auth-errors";
import { recoveryRedirectUrl, signupRedirectUrl } from "@/lib/actions/auth-confirm";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult, ErrorLike } from "@/lib/actions/result";
import { forgetTillSession } from "@/lib/pos/till-session";
import { getBrowserClient } from "@/lib/supabase/browser";
import { normalizeCode, staleFactors, twoStepMode } from "@/lib/actions/two-step";
import type { Factor } from "@/lib/actions/two-step";

// Browser-side auth calls (client-only module, enforced by the `client-only` import). Components reach Supabase Auth only through this file.
// Every call returns the unified ActionResult, so forms reuse useActionForm and the error messages.
// Never log arguments or results here: they hold passwords and tokens.

type AuthApi = ReturnType<typeof getBrowserClient>["auth"];

export type Credentials = { email: string; password: string };
export type SignUpOutcome = { signedIn: boolean };
/** The account's two-step state: `factorId` is its verified authenticator (null: none); `aal` is this session's level. */
export type TwoStepStatus = { factorId: string | null; aal: "aal1" | "aal2" | null };
/** A new authenticator to confirm: the QR (an SVG data URL from GoTrue) and the same secret for typing by hand. */
export type TwoStepEnrollment = { factorId: string; qr: string; secret: string };

/** GoTrue MFA errors -> the unified result. A wrong or expired code is a field error of `code`; no aal2 for a removal is MFA_REQUIRED. */
export function mapMfaError(error: ErrorLike): ActionResult<never> {
  switch (error.code) {
    case "mfa_verification_failed":
    case "mfa_verification_rejected":
    case "mfa_challenge_expired":
      return fail("VALIDATION_FAILED", { errors: [{ field: "code", code: "invalid" }] });
    case "insufficient_aal":
      return fail("MFA_REQUIRED");
    case "mfa_totp_enroll_not_enabled":
    case "mfa_totp_verify_not_enabled":
      return fail("UNKNOWN", { reason: "mfa_disabled" });
    default:
      return mapAuthError(error);
  }
}

export function createBrowserAuth(
  getAuth: () => AuthApi = () => getBrowserClient().auth,
  getOrigin: () => string = () => window.location.origin,
) {
  const captcha = (token?: string) => (token ? { captchaToken: token } : {});
  const verifyCode = async (factorId: string, raw: string): Promise<ActionResult<null>> => {
    const code = normalizeCode(raw);
    if (!code) return fail("VALIDATION_FAILED", { errors: [{ field: "code", code: "invalid" }] });
    const { error } = await getAuth().mfa.challengeAndVerify({ factorId, code });
    return error ? mapMfaError(error) : ok(null);
  };

  return {
    async signIn({ email, password }: Credentials, captchaToken?: string): Promise<ActionResult<null>> {
      const { error } = await getAuth().signInWithPassword({ email, password, options: captcha(captchaToken) });
      if (error) return mapAuthError(error);
      // a new session in this browser: the till no longer trusts its cached account offline (nav N4b round 1, D3)
      if (typeof window !== "undefined") forgetTillSession(window.localStorage);
      return ok(null);
    },

    /** signedIn=true when the project returned a session (confirmation off); false when a link was emailed. */
    async signUp(
      { email, password }: Credentials,
      opts: { next?: string; captchaToken?: string } = {},
    ): Promise<ActionResult<SignUpOutcome>> {
      const { data, error } = await getAuth().signUp({
        email,
        password,
        options: { emailRedirectTo: signupRedirectUrl(getOrigin(), opts.next), ...captcha(opts.captchaToken) },
      });
      if (error) return mapAuthError(error);
      if (data.session !== null && typeof window !== "undefined") forgetTillSession(window.localStorage);
      return ok({ signedIn: data.session !== null });
    },

    async resendSignup(
      email: string,
      opts: { next?: string; captchaToken?: string } = {},
    ): Promise<ActionResult<null>> {
      const { error } = await getAuth().resend({
        type: "signup",
        email,
        options: { emailRedirectTo: signupRedirectUrl(getOrigin(), opts.next), ...captcha(opts.captchaToken) },
      });
      return error ? mapAuthError(error) : ok(null);
    },

    /** Succeeds for unknown emails too (Supabase does not reveal them); the page shows one neutral message. */
    async requestPasswordReset(email: string, captchaToken?: string): Promise<ActionResult<null>> {
      const { error } = await getAuth().resetPasswordForEmail(email, {
        redirectTo: recoveryRedirectUrl(getOrigin()),
        ...captcha(captchaToken),
      });
      // GoTrue answers 429 `over_email_send_rate_limit` only for an EXISTING account that was mailed a moment ago:
      // showing it would reveal the account, so it is the same neutral success. The per-IP 429
      // (`over_request_rate_limit`) does not depend on the account and stays a visible error.
      if (error?.code === "over_email_send_rate_limit") return ok(null);
      return error ? mapAuthError(error) : ok(null);
    },

    /** The verified authenticator of the account (GoTrue reads the user afresh) and this session's level. */
    async twoStepStatus(): Promise<ActionResult<TwoStepStatus>> {
      const auth = getAuth();
      const [{ data, error }, level] = await Promise.all([auth.mfa.listFactors(), auth.mfa.getAuthenticatorAssuranceLevel()]);
      if (error) return mapMfaError(error);
      const mode = twoStepMode((data?.all ?? []) as Factor[]);
      const aal = level.data?.currentLevel;
      return ok({ factorId: mode.mode === "challenge" ? mode.factorId : null, aal: aal === "aal2" ? "aal2" : aal === "aal1" ? "aal1" : null });
    },

    /** Starts a new authenticator (after removing the unconfirmed ones an abandoned setup left behind). */
    async twoStepEnroll(): Promise<ActionResult<TwoStepEnrollment>> {
      const auth = getAuth();
      const listed = await auth.mfa.listFactors();
      if (listed.error) return mapMfaError(listed.error);
      for (const id of staleFactors((listed.data?.all ?? []) as Factor[])) await auth.mfa.unenroll({ factorId: id }).catch(() => undefined);
      // the name is shown in the authenticator app next to the account; it must be unique per account (GoTrue)
      const { data, error } = await auth.mfa.enroll({ factorType: "totp", issuer: "Mizan", friendlyName: `Mizan ${Date.now()}` });
      if (error) return mapMfaError(error);
      return ok({ factorId: data.id, qr: data.totp.qr_code, secret: data.totp.secret });
    },

    /** Checks a code of the authenticator: the session becomes aal2 (the first check also confirms a new authenticator). */
    twoStepVerify: verifyCode,

    /** Turns two-step off: a fresh code first (GoTrue removes a verified factor only from an aal2 session), then the removal. */
    async twoStepDisable(factorId: string, raw: string): Promise<ActionResult<null>> {
      const auth = getAuth();
      const verified = await verifyCode(factorId, raw);
      if (!verified.ok) return verified;
      const { error } = await auth.mfa.unenroll({ factorId });
      if (error) return mapMfaError(error);
      // the token still says aal2 until it is refreshed (Supabase docs): refresh now so the next page sees the change
      await auth.refreshSession().catch(() => undefined);
      return ok(null);
    },

    async updatePassword(password: string): Promise<ActionResult<null>> {
      const auth = getAuth();
      const { error } = await auth.updateUser({ password });
      if (error) return mapAuthError(error);
      // Every other device that held a session (or the stolen one that triggered the reset) is signed out.
      // Best effort: the password is already changed, so a failure here must not read as a failed reset.
      await auth.signOut({ scope: "others" }).catch(() => undefined);
      return ok(null);
    },
  };
}

export const browserAuth = createBrowserAuth();
