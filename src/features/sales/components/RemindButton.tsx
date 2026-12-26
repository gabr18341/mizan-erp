"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Link } from "@/components/ui/Link";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { phoneState, whatsappLink } from "@/lib/whatsapp";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { debtReminderAction } from "../actions";
import { openPending } from "./wa-window";
import { PhoneHint } from "./PhoneHint";
import { reminderMessage, statementLinkError } from "./share-messages";
import type { PhoneFix } from "./customer-links";

/**
 * «ذكّر بالدين» of one debtor (PRD 04 §7, T7-C): a ready message with what is overdue out of what he owes, and the link of his statement,
 * frozen now (the page the customer opens says «كما في <today>»). Disabled, with the reason, when the customer has no usable phone; the
 * WhatsApp window opens inside the click and gets its address when the link is ready. Only a wa.me link: nothing is sent by itself.
 */
export function RemindButton({ companyId, customerId, name, phone, total, overdue, canLink, phoneFix, template }: {
  companyId: string; customerId: string; name: string; phone: string | null; total: string;
  /** what is past its due date, formatted; "" when nothing is overdue (the message then names the balance alone) */
  overdue: string;
  /** the member covers every branch: only he can make the statement link; any other sends the reminder as text */
  canLink: boolean;
  /** the company's own text (whatsapp_template.reminder, nav round N4); sent without its {link} when there is no link (T007c) */
  template?: string | null;
  /** how the user fixes a missing or wrong phone (nav round N1) */
  phoneFix?: PhoneFix;
}) {
  const t = useTranslations("sales.share");
  const te = useTranslations("errors");
  const td = useTranslations("sales.debts");
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);
  const [fallback, setFallback] = useState<string | null>(null);
  const [note, setNote] = useState<string | null>(null);
  const state = phoneState(phone);

  async function remind() {
    if (pending || state !== "ok") return;
    setError(null);
    setFallback(null);
    setNote(null);
    const win = openPending(); // before any await: the click's gesture is still alive
    let stale = false;
    setPending(true);
    try {
      const res = await debtReminderAction({ companyId, customerId, withLink: canLink }).catch((e: unknown) => { stale = isStaleActionError(e); return null; });
      if (!res) { win.close(); return setError(stale ? te("staleVersion") : t("failed")); }
      if (!res.ok) { win.close(); return setError(statementLinkError(t, te, res)); }
      if (res.data.linkLimited) setNote(t("linkLimitedNote"));
      const text = reminderMessage({
        template,
        texts: { withOverdue: t("reminderStatementText"), balanceOnly: t("reminderBalanceText"), noLink: t("reminderNoLink") },
        vars: { customer_name: name, total, overdue, number: res.data.number },
        link: res.data.token ? `${window.location.origin}/share/${res.data.token}` : null,
      });
      const wa = whatsappLink(phone, text);
      if (!wa) { win.close(); return setError(t("badPhone")); }
      if (!win.go(wa)) setFallback(wa);
    } finally {
      setPending(false);
    }
  }

  return (
    <>
      <Button type="button" pending={pending} pendingLabel={t("preparing")} disabled={state !== "ok"} onClick={() => void remind()}>{td("remindDebt")}</Button>
      <PhoneHint state={state} fix={phoneFix} />
      <ErrorAlert error={error} />
      {note ? <Text variant="meta">{note}</Text> : null}
      {fallback ? <Link href={fallback}>{t("openWhatsapp")}</Link> : null}
    </>
  );
}
