import "client-only";
import { mapAuthError } from "@/lib/actions/auth-errors";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult, ErrorLike } from "@/lib/actions/result";
import { normalizeCode, staleFactors, twoStepMode } from "@/lib/actions/two-step";
import type { Factor } from "@/lib/actions/two-step";
import { getBrowserClient } from "@/lib/supabase/browser";

// Two-step verification in the browser (Supabase Auth MFA, TOTP; T005 Task 13b). Apart from browser-auth.ts so the sign-in, sign-up and
// reset pages do not carry it. Never log arguments or results here: they hold codes and the authenticator's secret.

type AuthApi = ReturnType<typeof getBrowserClient>["auth"];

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

export function createTwoStepAuth(getAuth: () => AuthApi = () => getBrowserClient().auth) {
  const verifyCode = async (factorId: string, raw: string): Promise<ActionResult<null>> => {
    const code = normalizeCode(raw);
    if (!code) return fail("VALIDATION_FAILED", { errors: [{ field: "code", code: "invalid" }] });
    const { error } = await getAuth().mfa.challengeAndVerify({ factorId, code });
    return error ? mapMfaError(error) : ok(null);
  };

  return {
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

  };
}

export const twoStepAuth = createTwoStepAuth();
