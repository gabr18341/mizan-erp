"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Link } from "@/components/ui/Link";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { phoneState, renderTemplate, whatsappLink, withLinkPlaceholder } from "@/lib/whatsapp";
import { debtReminderAction } from "../actions";
import { openPending } from "./wa-window";
import { PhoneHint } from "./PhoneHint";
import type { PhoneFix } from "./customer-links";

/**
 * «تذكير واتساب» of one debtor: a ready message with what he owes and the link of his oldest open invoice (PRD 04 §7). Disabled, with the
 * reason, when the customer has no usable phone; the WhatsApp window opens inside the click and gets its address when the link is ready.
 */
export function RemindButton({ companyId, customerId, name, phone, total, phoneFix, template }: { companyId: string; customerId: string; name: string; phone: string | null; total: string; /** the company's own text (whatsapp_template.reminder, nav round N4); used when there is a link to send */ template?: string | null; /** how the user fixes a missing or wrong phone (nav round N1) */ phoneFix?: PhoneFix }) {
  const t = useTranslations("sales.share");
  const te = useTranslations("errors");
  const td = useTranslations("sales.debts");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [fallback, setFallback] = useState<string | null>(null);
  const state = phoneState(phone);

  async function remind() {
    if (pending || state !== "ok") return;
    setError(null);
    setFallback(null);
    const win = openPending(); // before any await: the click's gesture is still alive
    let stale = false;
    setPending(true);
    try {
      const res = await debtReminderAction({ companyId, customerId }).catch((e: unknown) => { stale = isStaleActionError(e); return null; });
      if (!res?.ok) { win.close(); return setError(stale ? te("staleVersion") : t("failed")); }
      const vars = { customer_name: name, total, number: res.data.number ?? "" };
      const text = res.data.token
        ? renderTemplate(withLinkPlaceholder(template || t("reminderText")), { ...vars, link: `${window.location.origin}/share/${res.data.token}` })
        : renderTemplate(t("reminderNoLink"), vars);
      const wa = whatsappLink(phone, text);
      if (!wa) { win.close(); return setError(t("badPhone")); }
      if (!win.go(wa)) setFallback(wa);
    } finally {
      setPending(false);
    }
  }

  return (
    <>
      <Button type="button" pending={pending} pendingLabel={t("preparing")} disabled={state !== "ok"} onClick={() => void remind()}>{td("remind")}</Button>
      <PhoneHint state={state} fix={phoneFix} />
      {error ? <Text variant="meta">{error}</Text> : null}
      {fallback ? <Link href={fallback}>{t("openWhatsapp")}</Link> : null}
    </>
  );
}
