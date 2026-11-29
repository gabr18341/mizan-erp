"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect } from "react";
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
  const router = useRouter();
  const form = useActionForm(resetClient);
  const done = form.result?.ok === true;

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    const res = await form.submit({ password: String(data.get("password")), confirm: String(data.get("confirm")) });
    // The password changed: close the recovery window (best effort; it also expires on its own after 15 minutes).
    if (res?.ok) await clearRecoveryAction().catch(() => undefined);
  }

  // Success message first, then on to the account (the recovery session is a normal signed-in session).
  useEffect(() => {
    if (!done) return;
    const id = window.setTimeout(() => {
      router.replace("/");
      router.refresh();
    }, 1500);
    return () => window.clearTimeout(id);
  }, [done, router]);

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
