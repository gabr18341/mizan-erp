"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { signupAction } from "../actions";

export function SignupForm({ next }: { next: string }) {
  const t = useTranslations("auth.signup");
  const f = useTranslations("fields");
  const router = useRouter();
  const form = useActionForm(signupAction);
  const [needsConfirmation, setNeedsConfirmation] = useState(false);
  const [done, setDone] = useState(false);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    const res = await form.submit({ email: String(data.get("email")), password: String(data.get("password")) });
    if (!res?.ok) return;
    if ((res.data as { signedIn?: boolean } | null)?.signedIn) {
      setDone(true);
      router.replace(next);
      router.refresh();
    } else {
      setNeedsConfirmation(true);
    }
  }

  return (
    <form onSubmit={onSubmit} className="mz-stack">
      {form.error ? <Banner tone="error">{form.error}</Banner> : null}
      {needsConfirmation ? <Banner tone="info">{t("confirmEmail")}</Banner> : null}
      <Field label={f("email")} name="email" type="email" autoComplete="email" dir="ltr" required error={form.fields.email} />
      <Field
        label={f("password")}
        name="password"
        type="password"
        autoComplete="new-password"
        dir="ltr"
        required
        minLength={8}
        maxLength={72}
        hint={t("passwordHint")}
        error={form.fields.password}
      />
      <Button variant="primary" type="submit" block disabled={form.pending || done}>
        {t("submit")}
      </Button>
    </form>
  );
}
