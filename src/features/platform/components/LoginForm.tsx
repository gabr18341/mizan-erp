"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { loginAction } from "../actions";

export function LoginForm({ next }: { next: string }) {
  const t = useTranslations("auth.login");
  const f = useTranslations("fields");
  const router = useRouter();
  const form = useActionForm(loginAction);
  const [done, setDone] = useState(false);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    const res = await form.submit({ email: String(data.get("email")), password: String(data.get("password")) });
    if (res?.ok) {
      setDone(true);
      router.replace(next);
      router.refresh();
    }
  }

  // Wrong credentials are one answer, in the voice of the design system: what to do next.
  const failed = form.result && !form.result.ok ? form.result : null;
  const error =
    failed?.code === "NOT_AUTHENTICATED"
      ? (failed.detail as { reason?: string } | undefined)?.reason === "email_not_confirmed"
        ? t("confirmEmail")
        : t("invalid")
      : form.error;

  return (
    <form onSubmit={onSubmit} className="mz-stack">
      {error ? <Banner tone="error">{error}</Banner> : null}
      <Field label={f("email")} name="email" type="email" autoComplete="email" dir="ltr" required error={form.fields.email} />
      <Field label={f("password")} name="password" type="password" autoComplete="current-password" dir="ltr" required error={form.fields.password} />
      <Button variant="primary" type="submit" block disabled={form.pending || done}>
        {t("submit")}
      </Button>
    </form>
  );
}
