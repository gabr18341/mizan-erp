import type { z } from "zod";
import { fail } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { browserAuth } from "@/lib/auth/browser-auth";
import type { SignUpOutcome } from "@/lib/auth/browser-auth";
import { emailOnlySchema, loginSchema, resetPasswordSchema, signupSchema } from "../schemas";

// Glue between the auth forms and the browser auth module: zod first (UX validation, same schemas as before),
// then exactly one Supabase Auth call. Results are the unified ActionResult, so forms use useActionForm.

type WithCaptcha<T> = T & { captchaToken?: string };

/** VALIDATION_FAILED in the shape useErrorMessages reads; a refine() mismatch gets its own field message. */
function invalid(error: z.ZodError): ActionResult<never> {
  return fail("VALIDATION_FAILED", {
    errors: error.issues.map((i) => ({
      field: i.path.map(String).join("."),
      code: i.code === "custom" ? "mismatch" : i.code,
    })),
  });
}

export async function signInClient(input: WithCaptcha<{ email: string; password: string }>) {
  const parsed = loginSchema.safeParse(input);
  return parsed.success ? browserAuth.signIn(parsed.data, input.captchaToken) : invalid(parsed.error);
}

export async function signUpClient(
  input: WithCaptcha<{ email: string; password: string; next?: string }>,
): Promise<ActionResult<SignUpOutcome>> {
  const parsed = signupSchema.safeParse(input);
  return parsed.success
    ? browserAuth.signUp(parsed.data, { next: input.next, captchaToken: input.captchaToken })
    : invalid(parsed.error);
}

export async function resendClient(input: WithCaptcha<{ email: string; next?: string }>) {
  const parsed = emailOnlySchema.safeParse(input);
  return parsed.success
    ? browserAuth.resendSignup(parsed.data.email, { next: input.next, captchaToken: input.captchaToken })
    : invalid(parsed.error);
}

export async function forgotClient(input: WithCaptcha<{ email: string }>) {
  const parsed = emailOnlySchema.safeParse(input);
  return parsed.success ? browserAuth.requestPasswordReset(parsed.data.email, input.captchaToken) : invalid(parsed.error);
}

export async function resetClient(input: { password: string; confirm: string }) {
  const parsed = resetPasswordSchema.safeParse(input);
  return parsed.success ? browserAuth.updatePassword(parsed.data.password) : invalid(parsed.error);
}
