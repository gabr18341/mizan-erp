"use client";

import { useTranslations } from "next-intl";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { clearRecoveryAction } from "../actions";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { resetClient } from "./auth-client";

export function ResetPasswordForm() {
  const t = useTranslations("auth.reset");
  const f = useTranslations("fields");
  const form = useActionForm(resetClient);
  const done = form.result?.ok === true;

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    const res = await form.submit({ password: String(data.get("password")), confirm: String(data.get("confirm")) });
    // The password changed: the action closes the recovery window and redirects to the visitor's home (the success message
    // stays until that page renders). Nothing here navigates, so the gated page is never re-rendered without its cookie.
    if (res?.ok) await clearRecoveryAction();
  }

  if (done) return <Banner tone="info">{t("done")}</Banner>;

  return (
    <form onSubmit={onSubmit} className="mz-stack">
      <p className="mz-body">{t("intro")}</p>
      {form.error ? <Banner tone="error">{form.error}</Banner> : null}
      <Field
        label={f("newPassword")}
        name="password"
        type="password"
        autoComplete="new-password"
        dir="ltr"
        required
        minLength={8}
        maxLength={72}
        error={form.fields.password}
      />
      <Field
        label={f("confirmPassword")}
        name="confirm"
        type="password"
        autoComplete="new-password"
        dir="ltr"
        required
        error={form.fields.confirm}
      />
      <Button variant="primary" type="submit" block disabled={form.pending}>
        {t("submit")}
      </Button>
    </form>
  );
}
