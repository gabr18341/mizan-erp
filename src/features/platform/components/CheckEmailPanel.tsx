"use client";

import { useTranslations } from "next-intl";
import Link from "next/link";
import { useMemo, useState, useSyncExternalStore } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { TurnstileWidget, useTurnstile } from "@/components/Turnstile";
import { authReason } from "@/lib/actions/auth-errors";
import { parsePending, readPendingRaw } from "@/lib/auth/pending";
import { safeNext } from "@/lib/actions/safe-next";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useResendCooldown } from "@/lib/hooks/useResendCooldown";
import { resendClient } from "./auth-client";

const subscribe = () => () => {};

/**
 * After sign-up (confirmation on): shows the address and resends the link, with a visible 60 s wait.
 * The address comes from sessionStorage (written at sign-up), never from the URL.
 */
export function CheckEmailPanel() {
  const t = useTranslations("auth.checkEmail");
  const ta = useTranslations("auth");
  const f = useTranslations("fields");
  const raw = useSyncExternalStore(subscribe, readPendingRaw, () => null);
  const pending = useMemo(() => parsePending(raw), [raw]);
  const email = pending?.email ?? null;
  const next = safeNext(pending?.next);
  const captcha = useTurnstile();
  const form = useActionForm(resendClient);
  // Arrived without an address (e.g. from a dead link): ask for it, then the same resend applies.
  const [typed, setTyped] = useState("");
  const address = (email ?? typed).trim();
  const cooldown = useResendCooldown(address);
  const waiting = cooldown.remaining > 0;

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (waiting) return;
    const res = await form.submit({ email: address, next, captchaToken: captcha.token });
    if (res?.ok) cooldown.start();
    if (captcha.enabled) captcha.reset(); // a token is single use
  }

  const error = authReason(form.result) === "captcha" ? ta("captchaFailed") : form.error;
  return (
    <form onSubmit={onSubmit} className="mz-stack">
      {email ? (
        <p className="mz-body">
          {t("intro")} <bdi dir="ltr"><strong>{email}</strong></bdi>
        </p>
      ) : (
        <p className="mz-body">{t("introNoEmail")}</p>
      )}
      <p className="mz-meta">{t("hint")}</p>
      {error ? <Banner tone="error">{error}</Banner> : null}
      {form.result?.ok ? <Banner tone="info">{t("resent")}</Banner> : null}
      {email ? null : (
        <Field
          label={f("email")}
          name="email"
          type="email"
          autoComplete="email"
          dir="ltr"
          required
          value={typed}
          onChange={(e) => setTyped(e.target.value)}
          error={form.fields.email}
        />
      )}
      <TurnstileWidget captcha={captcha} action="resend" />
      <Button variant="primary" type="submit" block disabled={form.pending || waiting || address === "" || captcha.blocked}>
        {waiting ? t("resendIn", { seconds: cooldown.remaining }) : t("resend")}
      </Button>
      <p className="mz-meta">
        <Link className="mz-link mz-link--tap" href="/login">
          {t("toLogin")}
        </Link>
      </p>
    </form>
  );
}
