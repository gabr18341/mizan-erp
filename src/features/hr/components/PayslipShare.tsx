"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Link } from "@/components/ui/Link";
import { Row } from "@/components/ui/layout";
import { openPending } from "@/features/sales/components/wa-window";
import { phoneState, whatsappLink } from "@/lib/whatsapp";
import { PrintInApp } from "@/features/sales/components/PrintInApp";
import { payslipPrintHref } from "@/lib/print/in-app";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { ErrorAlert } from "@/components/ui/Alert";
import { payslipTokenAction } from "../actions";

/**
 * A payslip's way out (H10, carry 5): «أرسل القسيمة» opens WhatsApp with the employee's number and the public link (7 days, no bank, no
 * id; the message names the month, no amount); «اطبع» prints the same slip with the
 * company's logo from its page inside the app: no link is made. Without a usable phone: «أضف الهاتف»
 * on his card, and back here.
 */
export function PayslipShare({ companyId, runId, lineId, name, month, phone, phoneHref }: {
  companyId: string; runId: string; lineId: string; name: string; month: string; phone: string | null; phoneHref: string;
}) {
  const t = useTranslations("hr.payslip");
  const [pending, setPending] = useState(false);
  const [message, setMessage] = useErrorState<string | null>(null);
  const [fallback, setFallback] = useState<string | null>(null);
  const state = phoneState(phone);

  async function send() {
    if (pending) return;
    setMessage(null);
    setFallback(null);
    const win = openPending();
    setPending(true);
    try {
      const res = await payslipTokenAction({ companyId, lineId }).catch(() => undefined);
      if (!res?.ok) { win.close(); setMessage(t("failed")); return; }
      const url = `${window.location.origin}/share/${res.data.token}`;
      const target = whatsappLink(phone, t("message", { name, month, link: url }));
      if (!target) { win.close(); setMessage(t("badPhone")); return; }
      if (!win.go(target)) setFallback(target);
    } finally {
      setPending(false);
    }
  }

  return (
    <Row>
      {state === "ok" ? (
        <Button icon="message" pending={pending} disabled={pending} onClick={() => void send()} data-testid={`slip-send-${lineId}`}>{t("send")}</Button>
      ) : <Button variant="ghost" href={phoneHref}>{t("addPhone")}</Button>}
      <PrintInApp href={payslipPrintHref(companyId, lineId, runId)} label={t("print")} icon="print" disabled={pending} testId={`slip-print-${lineId}`} />
      <ErrorAlert error={message} />
      {fallback ? <Link href={fallback}>{t("open")}</Link> : null}
    </Row>
  );
}
