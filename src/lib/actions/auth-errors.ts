import { fail, toActionError } from "./result";
import type { ActionResult, ErrorLike } from "./result";

/** Why a NOT_AUTHENTICATED / VALIDATION_FAILED result carries `detail.reason` (no new ErrorCode). */
export type AuthReason = "email_not_confirmed" | "captcha" | "network" | "reauthenticate";

/**
 * Supabase Auth error -> unified ActionResult (shared by the browser auth calls and the server-side OTP check).
 * Bad credentials are one answer (no account oracle); everything else maps like an RPC error.
 */
export function mapAuthError(error: ErrorLike & { name?: string }): ActionResult<never> {
  // the request never got an answer: said as every other lost connection is, not as «something unexpected»
  // (500 is an answer: the database refused the write, and no better line helps)
  if (error.name === "AuthRetryableFetchError") return error.status === 500 ? fail("UNKNOWN") : fail("UNKNOWN", { reason: "network" satisfies AuthReason });
  switch (error.code) {
    case "invalid_credentials":
      return fail("NOT_AUTHENTICATED");
    // Signed up but never opened the confirmation link: tell the user what to do.
    case "email_not_confirmed":
      return fail("NOT_AUTHENTICATED", { reason: "email_not_confirmed" satisfies AuthReason });
    case "weak_password":
      // the pages check the length themselves (schemas.ts): what is left is a password that is easy to guess or was leaked
      return fail("VALIDATION_FAILED", { errors: [{ field: "password", code: "weak" }] });
    case "same_password":
      return fail("VALIDATION_FAILED", { errors: [{ field: "password", code: "same" }] });
    // «Secure password change»: a session older than a day proves the mailbox again before it sets a password
    case "reauthentication_needed":
    case "reauthentication_not_valid":
      return fail("VALIDATION_FAILED", { reason: "reauthenticate" satisfies AuthReason });
    case "session_not_found":
      return fail("NOT_AUTHENTICATED");
    case "user_already_exists":
    case "email_exists":
      return fail("DUPLICATE", { field: "email" });
    case "captcha_failed":
      return fail("VALIDATION_FAILED", { reason: "captcha" satisfies AuthReason });
    // A password change by an account with an authenticator, from a session without its code (e.g. a recovery link): GoTrue answers
    // 401 insufficient_aal. It is not a sign-in problem: the second step is missing.
    case "insufficient_aal":
      return fail("MFA_REQUIRED");
    default:
      return fail(toActionError(error).code);
  }
}

/** The reason carried by a failed result, when there is one. */
export function authReason(result: ActionResult<unknown> | undefined): AuthReason | undefined {
  if (!result || result.ok) return undefined;
  const reason = (result.detail as { reason?: unknown } | undefined)?.reason;
  return reason === "email_not_confirmed" || reason === "captcha" || reason === "network" || reason === "reauthenticate" ? reason : undefined;
}
