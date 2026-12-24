import "client-only";
import { mapAuthError } from "@/lib/actions/auth-errors";
import { recoveryRedirectUrl, signupRedirectUrl } from "@/lib/actions/auth-confirm";
import { normalizeCode } from "@/lib/actions/two-step";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { forgetTillSession } from "@/lib/pos/till-session";
import { getBrowserClient } from "@/lib/supabase/browser";

// Browser-side auth calls (client-only module, enforced by the `client-only` import). Components reach Supabase Auth only through this file.
// Every call returns the unified ActionResult, so forms reuse useActionForm and the error messages.
// Never log arguments or results here: they hold passwords and tokens.

/** Where the link of an invited person's confirmation e-mail leads; the page finds the invitation this browser was on (invite-stash.ts). */
const INVITE_PATH = "/invite";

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
     * T010, the invitation page: a new account of the invited e-mail. As signUp, with the name kept on the account (member_accept_invite makes it his
     * name) and one answer read differently: Supabase refuses a second code to the same address within a minute. The first one is on its way,
     * so that is `codeAlreadySent`, not an error. The confirmation e-mail's link comes back to /invite, without the invitation's token.
     */
    async signUpInvited(
      { email, password, name }: Credentials & { name: string }, captchaToken?: string,
    ): Promise<ActionResult<SignUpOutcome & { codeAlreadySent?: true }>> {
      const { data, error } = await getAuth().signUp({
        email, password,
        options: { emailRedirectTo: signupRedirectUrl(getOrigin(), INVITE_PATH), data: { full_name: name }, ...captcha(captchaToken) },
      });
      if (error?.code === "over_email_send_rate_limit") return ok({ signedIn: false, codeAlreadySent: true });
      if (error) return mapAuthError(error);
      if (data.session !== null && typeof window !== "undefined") forgetTillSession(window.localStorage);
      return ok({ signedIn: data.session !== null });
    },

    /** T010: the 6 digits of the confirmation e-mail: they prove the mailbox, confirm the account and open its session. */
    async verifySignupCode(email: string, raw: string): Promise<ActionResult<null>> {
      const code = normalizeCode(raw);
      if (!code) return fail("VALIDATION_FAILED", { errors: [{ field: "code", code: "invalid" }] });
      const { error } = await getAuth().verifyOtp({ email, token: code, type: "signup" });
      if (error?.code === "otp_expired") return fail("VALIDATION_FAILED", { errors: [{ field: "code", code: "invalid" }] });
      if (error) return mapAuthError(error);
      if (typeof window !== "undefined") forgetTillSession(window.localStorage);
      return ok(null);
    },

    /**
     * T010: the password of an account whose mailbox was proved a moment ago is the one HE typed. Supabase keeps the password of the FIRST sign-up of an
     * address that waits for its code, whoever made it: without this step a person who began twice would not know his password, and somebody
     * else who signed up with the invited address before him (whoever holds the copied link can) would know it. The same password again
     * is what most people have: an answer of «same password» is a success. A changed one signs every other session out.
     */
    async settlePassword(password: string, name?: string): Promise<ActionResult<null>> {
      const auth = getAuth();
      const { error } = await auth.updateUser({ password, ...(name ? { data: { full_name: name } } : {}) });
      if (error?.code === "same_password") return ok(null);
      if (error) return mapAuthError(error);
      await auth.signOut({ scope: "others" }).catch(() => undefined);
      return ok(null);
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
