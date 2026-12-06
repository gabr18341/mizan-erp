"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Select } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { renderTemplate, whatsappLink } from "@/lib/whatsapp";
import { shareTokenAction } from "../actions";

/**
 * «إرسال واتساب» for one document (PRD 04 §6): makes (or reuses) the document's public link, then opens wa.me with the customer's number
 * and a ready message that carries the link. Nothing is sent by itself: WhatsApp opens and the user presses send. «اطبع A4» opens the
 * same public page, printable, in one language or two.
 */
export function ShareActions({ companyId, docType, docId, phone, vars }: {
  companyId: string;
  docType: "sales_invoice" | "sales_return" | "customer_receipt";
  docId: string;
  phone: string | null;
  vars: { customer_name: string; number: string; total: string };
}) {
  const t = useTranslations("sales.share");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [lang, setLang] = useState<"ar" | "both">("ar");

  async function link(): Promise<string | null> {
    const res = await shareTokenAction({ companyId, docType, docId }).catch(() => null);
    if (!res?.ok) return null;
    return `${window.location.origin}/share/${res.data.token}${lang === "both" ? "?lang=both" : ""}`;
  }

  async function run(kind: "send" | "print") {
    setError(null);
    setPending(true);
    try {
      const url = await link();
      if (!url) return setError(t("failed"));
      if (kind === "print") {
        window.open(url, "_blank", "noopener");
        return;
      }
      const wa = whatsappLink(phone, renderTemplate(t("invoiceText"), { ...vars, link: url }));
      if (!wa) return setError(t("badPhone"));
      window.open(wa, "_blank", "noopener");
    } finally {
      setPending(false);
    }
  }

  return (
    <Stack>
      {error ? <Alert tone="error">{error}</Alert> : null}
      <Select label={t("langLabel")} value={lang} onChange={(e) => setLang(e.target.value as "ar" | "both")}
        options={[{ value: "ar", label: t("langAr") }, { value: "both", label: t("langBoth") }]} />
      <Actions>
        <Button variant="primary" type="button" pending={pending} pendingLabel={t("preparing")} onClick={() => void run("send")}>{t("send")}</Button>
        <Button type="button" disabled={pending} onClick={() => void run("print")}>{t("print")}</Button>
      </Actions>
    </Stack>
  );
}
