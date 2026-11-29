import { mapAuthError } from "@/lib/actions/auth-errors";
import { recoveryRedirectUrl, signupRedirectUrl } from "@/lib/actions/auth-confirm";
import { ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { getBrowserClient } from "@/lib/supabase/browser";

// Browser-side auth calls (client-only module). Components reach Supabase Auth only through this file.
// Every call returns the unified ActionResult, so forms reuse useActionForm and the error messages.
// Never log arguments or results here: they hold passwords and tokens.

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
      return error ? mapAuthError(error) : ok(null);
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
      return error ? mapAuthError(error) : ok({ signedIn: data.session !== null });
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
      return error ? mapAuthError(error) : ok(null);
    },

    async updatePassword(password: string): Promise<ActionResult<null>> {
      const { error } = await getAuth().updateUser({ password });
      return error ? mapAuthError(error) : ok(null);
    },
  };
}

export const browserAuth = createBrowserAuth();
