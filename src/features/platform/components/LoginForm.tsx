"use client";

import { useTranslations } from "next-intl";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { PasswordField } from "@/components/ui/PasswordField";
import { TurnstileWidget, useTurnstile } from "@/components/Turnstile";
import { authReason } from "@/lib/actions/auth-errors";
import { writePending } from "@/lib/auth/pending";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { signInClient } from "./auth-client";

export function LoginForm({ next }: { next: string }) {
  const t = useTranslations("auth.login");
  const ta = useTranslations("auth");
  const f = useTranslations("fields");
  const router = useRouter();
  const captcha = useTurnstile();
  const form = useActionForm(signInClient);
  const [done, setDone] = useState(false);
  const [email, setEmail] = useState("");

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    const res = await form.submit({
      email: String(data.get("email")),
      password: String(data.get("password")),
      captchaToken: captcha.token,
    });
    if (res?.ok) {
      setDone(true);
      router.replace(next);
      router.refresh();
    } else if (captcha.enabled) {
      captcha.reset(); // a token is single use
    }
  }

  // Wrong credentials are one answer, in the voice of the design system: what to do next.
  const reason = authReason(form.result);
  const failed = form.result && !form.result.ok ? form.result : null;
  const error =
    reason === "captcha"
      ? ta("captchaFailed")
      : failed?.code === "NOT_AUTHENTICATED"
        ? reason === "email_not_confirmed"
          ? t("confirmEmail")
          : t("invalid")
        : form.error;

  return (
    <form onSubmit={onSubmit} className="mz-stack">
      {error ? <Banner tone="error">{error}</Banner> : null}
      {failed?.code === "NOT_AUTHENTICATED" && reason !== "email_not_confirmed" ? <p className="mz-meta">{t("invalidInvited")}</p> : null}
      {reason === "email_not_confirmed" ? (
        <p className="mz-meta">
          <Link className="mz-link mz-link--tap" href="/check-email" onClick={() => writePending({ email: email.trim(), next })}>
            {t("resendConfirm")}
          </Link>
        </p>
      ) : null}
      <Field
        label={f("email")}
        name="email"
        type="email"
        autoComplete="email"
        dir="ltr"
        required
        value={email}
        onChange={(e) => setEmail(e.target.value)}
        error={form.fields.email}
      />
      <PasswordField
        label={f("password")}
        showLabel={f("showPassword")}
        name="password"
        autoComplete="current-password"
        dir="ltr"
        required
        error={form.fields.password}
      />
      <p className="mz-auth__forgot">
        <Link className="mz-link mz-link--tap" href="/forgot-password">
          {t("forgot")}
        </Link>
      </p>
      <TurnstileWidget captcha={captcha} action="login" />
      <Button variant="primary" type="submit" block pending={form.pending || done} pendingLabel={t("submitting")} disabled={captcha.blocked}>
        {t("submit")}
      </Button>
    </form>
  );
}
