"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Text } from "@/components/ui/text";
import { renderTemplate, whatsappLink } from "@/lib/whatsapp";
import { debtReminderAction } from "../actions";

/** «تذكير واتساب» of one debtor: a ready message with what he owes and the link of his oldest open invoice (PRD 04 §7). */
export function RemindButton({ companyId, customerId, name, phone, total }: { companyId: string; customerId: string; name: string; phone: string | null; total: string }) {
  const t = useTranslations("sales.share");
  const td = useTranslations("sales.debts");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function remind() {
    setError(null);
    setPending(true);
    try {
      const res = await debtReminderAction({ companyId, customerId }).catch(() => null);
      if (!res?.ok) return setError(t("failed"));
      const vars = { customer_name: name, total, number: res.data.number ?? "" };
      const text = res.data.token
        ? renderTemplate(t("reminderText"), { ...vars, link: `${window.location.origin}/share/${res.data.token}` })
        : renderTemplate(t("reminderNoLink"), vars);
      const wa = whatsappLink(phone, text);
      if (!wa) return setError(t("badPhone"));
      window.open(wa, "_blank", "noopener");
    } finally {
      setPending(false);
    }
  }

  return (
    <>
      <Button type="button" pending={pending} pendingLabel={t("preparing")} onClick={() => void remind()}>{td("remind")}</Button>
      {error ? <Text variant="meta">{error}</Text> : null}
    </>
  );
}
