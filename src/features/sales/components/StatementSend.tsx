"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Text } from "@/components/ui/text";
import { phoneState, renderTemplate, whatsappLink } from "@/lib/whatsapp";

/** Sends the customer his balance as of the statement's end date (a statement has no public page yet: the text carries the figure). */
export function StatementSend({ phone, name, total, date }: { phone: string | null; name: string; total: string; date: string }) {
  const t = useTranslations("sales.share");
  const ts = useTranslations("sales.statement");
  const [error, setError] = useState<string | null>(null);
  const state = phoneState(phone);
  function send() {
    if (state !== "ok") return;
    const wa = whatsappLink(phone, renderTemplate(t("statementText"), { customer_name: name, total }).replace("{date}", date));
    if (!wa) return setError(t("badPhone"));
    setError(null);
    window.open(wa, "_blank", "noopener");
  }
  return (
    <>
      {error ? <Alert tone="error">{error}</Alert> : null}
      <Button type="button" disabled={state !== "ok"} onClick={send}>{ts("send")}</Button>
      {state !== "ok" ? <Text variant="meta">{state === "missing" ? t("noPhone") : t("badPhone")}</Text> : null}
    </>
  );
}
