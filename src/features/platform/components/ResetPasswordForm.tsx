"use client";

import { useTranslations } from "next-intl";
import { useCallback, useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { clearRecoveryAction } from "../actions";
import { readStash } from "@/lib/auth/invite-stash";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { resetClient } from "./auth-client";

// The authenticator's code for an account with two-step verification (GoTrue changes its password only at aal2). Fetched when the
// page opens, like the settings' two-step part, so this page does not carry the MFA module up front.
const ResetTwoStepLazy = lazyRetry(() => import("./TwoStep").then((m) => m.ResetTwoStep));

export function ResetPasswordForm() {
  const t = useTranslations("auth.reset");
  const f = useTranslations("fields");
  const form = useActionForm(resetClient);
  const done = form.result?.ok === true;
  // "code": the two-step check (and its code, when the account needs one) comes before the password fields.
  const [step, setStep] = useState<"code" | "password">("code");
  const ready = useCallback(() => setStep("password"), []);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    const res = await form.submit({ password: String(data.get("password")), confirm: String(data.get("confirm")) });
    // The password changed: the action closes the recovery window and redirects to the visitor's home (the success message
    // stays until that page renders). Nothing here navigates, so the gated page is never re-rendered without its cookie.
    if (res?.ok) await clearRecoveryAction(readStash() ? "invite" : undefined);
    // the code was needed after all (the check could not be read): back to it, the banner says why
    else if (res && !res.ok && res.code === "MFA_REQUIRED") setStep("code");
  }

  if (done) return <Banner tone="info">{t("done")}</Banner>;

  if (step === "code") {
    return (
      <div className="mz-stack">
        {form.error ? <Banner tone="error">{form.error}</Banner> : null}
        <ResetTwoStepLazy onReady={ready} />
      </div>
    );
  }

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
