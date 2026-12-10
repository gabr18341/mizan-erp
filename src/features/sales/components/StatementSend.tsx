"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { phoneState, renderTemplate, whatsappLink, withTotalPlaceholder } from "@/lib/whatsapp";
import { PhoneHint } from "./PhoneHint";
import type { PhoneFix } from "./customer-links";

/** Sends the customer his balance as of the statement's end date (a statement has no public page yet: the text carries the figure). */
export function StatementSend({ phone, name, total, date, phoneFix, template }: { phone: string | null; name: string; total: string; date: string; /** the company's own text (whatsapp_template.statement, nav round N4) */ template?: string | null; /** how the user fixes a missing or wrong phone (nav round N1) */ phoneFix?: PhoneFix }) {
  const t = useTranslations("sales.share");
  const ts = useTranslations("sales.statement");
  const [error, setError] = useState<string | null>(null);
  const state = phoneState(phone);
  function send() {
    if (state !== "ok") return;
    const wa = whatsappLink(phone, renderTemplate(withTotalPlaceholder(template || t("statementText")), { customer_name: name, total, date }));
    if (!wa) return setError(t("badPhone"));
    setError(null);
    window.open(wa, "_blank", "noopener");
  }
  return (
    <>
      {error ? <Alert tone="error">{error}</Alert> : null}
      <Button type="button" disabled={state !== "ok"} onClick={send}>{ts("send")}</Button>
      <PhoneHint state={state} fix={phoneFix} />
    </>
  );
}
