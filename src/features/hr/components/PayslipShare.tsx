"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Link } from "@/components/ui/Link";
import { Row } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { openPending } from "@/features/sales/components/wa-window";
import { phoneState, whatsappLink } from "@/lib/whatsapp";
import { payslipTokenAction } from "../actions";

/**
 * A payslip's way out (H10, carry 5): «أرسل القسيمة» opens WhatsApp with the employee's number and the public link (7 days, no bank, no
 * id; the message names the month, no amount); «اطبع» opens the same page to print (A4 or the phone). Without a usable phone: «أضف الهاتف»
 * on his card, and back here.
 */
export function PayslipShare({ companyId, lineId, name, month, phone, phoneHref }: {
  companyId: string; lineId: string; name: string; month: string; phone: string | null; phoneHref: string;
}) {
  const t = useTranslations("hr.payslip");
  const [pending, setPending] = useState<"send" | "print" | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [fallback, setFallback] = useState<string | null>(null);
  const state = phoneState(phone);

  async function share(kind: "send" | "print") {
    if (pending) return;
    setMessage(null);
    setFallback(null);
    const win = openPending();
    setPending(kind);
    try {
      const res = await payslipTokenAction({ companyId, lineId }).catch(() => undefined);
      if (!res?.ok) { win.close(); setMessage(t("failed")); return; }
      const url = `${window.location.origin}/share/${res.data.token}`;
      const target = kind === "print" ? url : whatsappLink(phone, t("message", { name, month, link: url }));
      if (!target) { win.close(); setMessage(t("badPhone")); return; }
      if (!win.go(target)) setFallback(target);
    } finally {
      setPending(null);
    }
  }

  return (
    <Row>
      {state === "ok" ? (
        <Button icon="message" pending={pending === "send"} disabled={pending !== null} onClick={() => void share("send")} data-testid={`slip-send-${lineId}`}>{t("send")}</Button>
      ) : <Button variant="ghost" href={phoneHref}>{t("addPhone")}</Button>}
      <Button icon="print" disabled={pending !== null} onClick={() => void share("print")} data-testid={`slip-print-${lineId}`}>{t("print")}</Button>
      {message ? <Text variant="meta">{message}</Text> : null}
      {fallback ? <Link href={fallback}>{t("open")}</Link> : null}
    </Row>
  );
}
