"use client";

import { useTranslations } from "next-intl";
import { Field } from "@/components/ui/Field";
import { AccountForPassword } from "@/components/ui/Invitation";
import { PasswordField } from "@/components/ui/PasswordField";

/** His name and the password he will sign in with. */
export function NameAndPassword({ email, name, fields }: { email: string; name?: string | null; fields?: Record<string, string | undefined> }) {
  const f = useTranslations("fields");
  const t = useTranslations("auth.signup");
  const s = useTranslations("invite.signup");
  return (
    <>
      <Field label={s("name")} name="name" autoComplete="name" required maxLength={120} hint={s("nameHint")} defaultValue={name ?? ""} error={fields?.name} />
      <AccountForPassword email={email} />
      <PasswordField label={f("password")} showLabel={f("showPassword")} name="password" autoComplete="new-password" dir="ltr" required minLength={8} maxLength={72}
        hint={t("passwordHint")} error={fields?.password} />
    </>
  );
}
