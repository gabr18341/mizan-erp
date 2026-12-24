"use client";

import { useTranslations } from "next-intl";
import { Field } from "@/components/ui/Field";
import { AccountForPassword } from "@/components/ui/Invitation";
import { PasswordField } from "@/components/ui/PasswordField";

/** His name, when it is asked, and the password he will sign in with. `existing`: the account has one: his own is typed here, or a new one that replaces it. */
export function NameAndPassword({ email, askName, existing, fields }: { email: string; askName: boolean; existing?: boolean; fields?: Record<string, string | undefined> }) {
  const f = useTranslations("fields");
  const t = useTranslations("auth.signup");
  const s = useTranslations("invite.signup");
  return (
    <>
      {askName ? <Field label={s("name")} name="name" autoComplete="name" required maxLength={120} hint={s("nameHint")} error={fields?.name} /> : null}
      <AccountForPassword email={email} />
      <PasswordField label={existing ? s("ownOrNew") : f("password")} showLabel={f("showPassword")} name="password" autoComplete={existing ? "current-password" : "new-password"} dir="ltr"
        required minLength={8} maxLength={72} hint={t("passwordHint")} error={fields?.password} />
    </>
  );
}
