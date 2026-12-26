"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Select } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { phoneState, renderTemplate, whatsappLink, withLinkPlaceholder } from "@/lib/whatsapp";
import { shareTokenAction } from "../actions";
import { openPending } from "./wa-window";
import { PhoneHint } from "./PhoneHint";
import { PrintInApp } from "./PrintInApp";
import { printHref } from "@/lib/print/in-app";
import type { InAppPaper } from "@/lib/print/in-app";
import type { PhoneFix } from "./customer-links";
import type { ShareDocType } from "@/types/sales";
import { useErrorState } from "@/lib/hooks/useErrorState";

const TEXT = { sales_invoice: "invoiceText", sales_return: "returnText", customer_receipt: "receiptText", sales_quote: "quoteText", purchase_order: "purchaseOrderText", customer_statement: "statementText" } as const satisfies Record<ShareDocType, string>;

/**
 * «إرسال واتساب» for one document (PRD 04 §6): makes (or reuses) the document's public link, then opens wa.me with the customer's number
 * and a ready message that carries the link. Nothing is sent by itself: WhatsApp opens and the user presses send. The window opens inside
 * the click (before the link is fetched) and gets its address after; «send» is disabled, with the reason, when the customer has no usable
 * phone, so no link is made for nothing (E4-I8). «اطبع A4» is the same paper with the company's logo, from its page inside the app: it
 * makes no link (owner, 2026-12-23). Both in one language or two.
 */
export function ShareActions({ companyId, docType, docId, phone, vars, phoneFix, template, onSent }: {
  companyId: string;
  /** after WhatsApp was opened with the message (a draft quote then becomes «sent», Open decision 3); never after a print */
  onSent?: () => void;
  /** the company's own WhatsApp text for this kind of document (settings whatsapp_template, nav round N4); absent = the app's text */
  template?: string | null;
  /** how the user fixes a missing or wrong phone (nav round N1) */
  phoneFix?: PhoneFix;
  docType: ShareDocType & InAppPaper;
  docId: string;
  phone: string | null;
  vars: { customer_name: string; number: string; total: string };
}) {
  const t = useTranslations("sales.share");
  const te = useTranslations("errors");
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);
  const [fallback, setFallback] = useState<string | null>(null);
  const [lang, setLang] = useState<"ar" | "both">("ar");
  const state = phoneState(phone);

  let stale = false;
  async function link(): Promise<string | null> {
    stale = false;
    const res = await shareTokenAction({ companyId, docType, docId }).catch((e: unknown) => { stale = isStaleActionError(e); return null; });
    if (!res?.ok) return null;
    return `${window.location.origin}/share/${res.data.token}${lang === "both" ? "?lang=both" : ""}`;
  }

  async function send() {
    if (pending || state !== "ok") return;
    setError(null);
    setFallback(null);
    const win = openPending(); // before any await: the click's gesture is still alive
    setPending(true);
    try {
      const url = await link();
      if (!url) { win.close(); return setError(stale ? te("staleVersion") : t("failed")); }
      const target = whatsappLink(phone, renderTemplate(withLinkPlaceholder(template || t(TEXT[docType])), { ...vars, link: url }));
      if (!target) { win.close(); return setError(t("badPhone")); }
      if (!win.go(target)) setFallback(target);
      else onSent?.(); // WhatsApp opened with the message (a blocked window waits for the fallback link's click)
    } finally {
      setPending(false);
    }
  }

  return (
    <Stack>
      <ErrorAlert error={error} />
      <Select label={t("langLabel")} value={lang} onChange={(e) => setLang(e.target.value as "ar" | "both")}
        options={[{ value: "ar", label: t("langAr") }, { value: "both", label: t("langBoth") }]} />
      <Actions>
        <Button variant="primary" type="button" pending={pending} pendingLabel={t("preparing")} disabled={state !== "ok"} onClick={() => void send()}>{t("send")}</Button>
        <PrintInApp href={printHref(companyId, docType, docId, lang === "both")} label={t("print")} disabled={pending} />
      </Actions>
      <PhoneHint state={state} fix={phoneFix} />
      {fallback ? <Link href={fallback} onClick={onSent}>{t("openWhatsapp")}</Link> : null}
    </Stack>
  );
}
