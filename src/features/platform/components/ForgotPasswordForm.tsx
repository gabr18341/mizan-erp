"use client";

import { useTranslations } from "next-intl";
import Link from "next/link";
import { useEffect, useRef } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { TurnstileWidget, useTurnstile } from "@/components/Turnstile";
import { authReason } from "@/lib/actions/auth-errors";
import { carriedForgotEmail, dropForgotEmail } from "@/lib/auth/invite-code";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { forgotClient } from "./auth-client";

export function ForgotPasswordForm() {
  const t = useTranslations("auth.forgot");
  const ta = useTranslations("auth");
  const f = useTranslations("fields");
  const captcha = useTurnstile();
  const form = useActionForm(forgotClient);
  const email = useRef<HTMLInputElement>(null);
  // T010: he came from an invitation, whose e-mail is given: it is filled in (after the page is up, the server does not know it)
  useEffect(() => {
    const given = carriedForgotEmail();
    if (given && email.current && !email.current.value) email.current.value = given;
    return dropForgotEmail;
  }, []);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    const res = await form.submit({ email: String(data.get("email")), captchaToken: captcha.token });
    if (!res?.ok && captcha.enabled) captcha.reset(); // a token is single use
  }

  // One neutral answer whether or not the address has an account (no account oracle).
  if (form.result?.ok) {
    return (
      <div className="mz-stack">
        <Banner tone="info">{t("sent")}</Banner>
        <Button block href="/login">
          {t("back")}
        </Button>
      </div>
    );
  }

  const error = authReason(form.result) === "captcha" ? ta("captchaFailed") : form.error;
  return (
    <form onSubmit={onSubmit} className="mz-stack">
      <p className="mz-body">{t("intro")}</p>
      {error ? <Banner tone="error">{error}</Banner> : null}
      <Field ref={email} label={f("email")} name="email" type="email" autoComplete="email" dir="ltr" required error={form.fields.email} />
      <TurnstileWidget captcha={captcha} action="forgot" />
      <Button variant="primary" type="submit" block disabled={form.pending || captcha.blocked}>
        {t("submit")}
      </Button>
      <p className="mz-meta">
        <Link className="mz-link mz-link--tap" href="/login">
          {t("back")}
        </Link>
      </p>
    </form>
  );
}
