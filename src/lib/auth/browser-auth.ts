import "client-only";
import { mapAuthError } from "@/lib/actions/auth-errors";
import { INVITE_PATH, recoveryRedirectUrl, signupRedirectUrl } from "@/lib/actions/auth-confirm";
import { emailCode } from "@/lib/actions/email-code";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { forgetTillSession } from "@/lib/pos/till-session";
import { getBrowserClient } from "@/lib/supabase/browser";

// Browser-side auth calls (client-only module, enforced by the `client-only` import). Components reach Supabase Auth only through this file.
// Every call returns the unified ActionResult, so forms reuse useActionForm and the error messages.
// Never log arguments or results here: they hold passwords and tokens.

/**
 * An account made by a code has a random password that nobody knows. This mark in its own metadata says so (private.password_chosen in the database), from the moment
 * it is made until one of our pages sets a password; null takes the mark away.
 */
const PENDING = { mz_password_pending: true };
const CHOSEN = { mz_password_pending: null };

type AuthApi = ReturnType<typeof getBrowserClient>["auth"];

export type Credentials = { email: string; password: string };
export type SignUpOutcome = { signedIn: boolean };

export function createBrowserAuth(
  getAuth: () => AuthApi = () => getBrowserClient().auth,
  getOrigin: () => string = () => window.location.origin,
) {
  const captcha = (token?: string) => (token ? { captchaToken: token } : {});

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

    /**
     * T010, the invitation page: a code to the invited e-mail, for everybody: whoever joins proves the mailbox now. `create`: an address without an account gets one that
     * waits for the code; one that was begun and never confirmed loses the password it was begun with (Supabase does that here, and the trigger
     * mz_invited_password_unproved when it is confirmed): whoever chose it did not prove the mailbox. A confirmed account is not changed: its password
     * stays, the code only opens it. The e-mail holds the code and no link: the redirect is not followed by anybody, supabase/templates/confirmation.html
     * knows by it that this is the invitation page asking. `wait`: seconds, when Supabase refused another e-mail to this address within a minute of
     * the last one: nothing was sent now, the last one is in the mailbox.
     */
    async requestInviteCode({ email, create }: { email: string; create: boolean }, captchaToken?: string): Promise<ActionResult<{ wait: number | null }>> {
      const { error } = await getAuth().signInWithOtp({
        email,
        options: { shouldCreateUser: create, emailRedirectTo: `${getOrigin()}${INVITE_PATH}`, ...(create ? { data: PENDING } : {}), ...captcha(captchaToken) },
      });
      if (error?.code === "over_email_send_rate_limit") {
        // «…you can only request this after 42 seconds»: this address. Without a number it is the whole project's limit, and no e-mail is on its way.
        const seconds = /after (\d+) second/i.exec(error.message)?.[1];
        return seconds ? ok({ wait: Math.max(1, Number(seconds)) }) : fail("RATE_LIMITED", { reason: "emails" });
      }
      return error ? mapAuthError(error) : ok({ wait: null });
    },

    /** T010: the code of the e-mail: it proves the mailbox, confirms the account and opens its session. */
    async verifyInviteCode(email: string, raw: string): Promise<ActionResult<null>> {
      const code = emailCode(raw);
      if (!code) return fail("VALIDATION_FAILED", { errors: [{ field: "code", code: "invalid" }] });
      const { error } = await getAuth().verifyOtp({ email, token: code, type: "email" });
      if (error?.code === "otp_expired") return fail("VALIDATION_FAILED", { errors: [{ field: "code", code: "invalid" }] });
      if (error) return mapAuthError(error);
      if (typeof window !== "undefined") forgetTillSession(window.localStorage);
      return ok(null);
    },

    /**
     * T010: what stands between a proved mailbox and the company. The account's password becomes the one typed: the first of an account that has none; for an account
     * that has one, the same (the owner of the account typed his own: nothing changes) or a new one, which replaces the old. Then EVERY other session of the
     * account is signed out, in each of these cases. So nobody who held this mailbox or knew its account's password before comes in behind him. It is a
     * success only when both are done, and the same press again does both again. `name`: given when the account has none yet.
     */
    async settlePassword(password: string, name: string): Promise<ActionResult<null>> {
      const auth = getAuth();
      const named = name.trim() ? { full_name: name.trim() } : null;
      const { error } = await auth.updateUser({ password, data: { ...CHOSEN, ...named } });
      if (error && error.code !== "same_password") return mapAuthError(error);
      // his own password: Supabase refuses the whole request, so the name goes alone
      if (error && named) {
        const { error: refused } = await auth.updateUser({ data: named });
        if (refused) return mapAuthError(refused);
      }
      const { error: stay } = await auth.signOut({ scope: "others" });
      return stay ? mapAuthError(stay) : ok(null);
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

    async updatePassword(password: string): Promise<ActionResult<null>> {
      const auth = getAuth();
      const { error } = await auth.updateUser({ password, data: CHOSEN });
      if (error) return mapAuthError(error);
      // Every other device that held a session (or the stolen one that triggered the reset) is signed out.
      // Best effort: the password is already changed, so a failure here must not read as a failed reset.
      await auth.signOut({ scope: "others" }).catch(() => undefined);
      return ok(null);
    },
  };
}

export const browserAuth = createBrowserAuth();
