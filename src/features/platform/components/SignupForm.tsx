"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { PasswordField } from "@/components/ui/PasswordField";
import { TurnstileWidget, useTurnstile } from "@/components/Turnstile";
import { authReason } from "@/lib/actions/auth-errors";
import { markResendSent } from "@/lib/auth/cooldown";
import { writePending } from "@/lib/auth/pending";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { signUpClient } from "./auth-client";
import { signupDestination } from "./signup-destination";

export function SignupForm({ next }: { next: string }) {
  const t = useTranslations("auth.signup");
  const ta = useTranslations("auth");
  const f = useTranslations("fields");
  const router = useRouter();
  const captcha = useTurnstile();
  const form = useActionForm(signUpClient);
  const [done, setDone] = useState(false);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    const email = String(data.get("email"));
    const res = await form.submit({
      email,
      password: String(data.get("password")),
      next,
      captchaToken: captcha.token,
    });
    if (!res?.ok) {
      if (captcha.enabled) captcha.reset(); // a token is single use
      return;
    }
    setDone(true);
    // The confirmation email was just sent: the check-email page starts its 60 s resend wait from now.
    if (!res.data.signedIn) {
      markResendSent(email);
      writePending({ email: email.trim(), next }); // read by /check-email; the address never goes into the URL
    }
    router.replace(signupDestination(res.data.signedIn, next));
    router.refresh();
  }

  const error = authReason(form.result) === "captcha" ? ta("captchaFailed") : form.error;

  return (
    <form onSubmit={onSubmit} className="mz-stack">
      {error ? <Banner tone="error">{error}</Banner> : null}
      <Field label={f("email")} name="email" type="email" autoComplete="email" dir="ltr" required error={form.fields.email} />
      <PasswordField
        label={f("password")}
        showLabel={f("showPassword")}
        name="password"
        autoComplete="new-password"
        dir="ltr"
        required
        minLength={8}
        maxLength={72}
        hint={t("passwordHint")}
        error={form.fields.password}
      />
      <TurnstileWidget captcha={captcha} action="signup" />
      <Button variant="primary" type="submit" block pending={form.pending || done} pendingLabel={t("submitting")} disabled={captcha.blocked}>
        {t("submit")}
      </Button>
    </form>
  );
}
