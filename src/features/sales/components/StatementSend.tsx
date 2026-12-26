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
import { shareTokenAction } from "../actions";
import { openPending } from "./wa-window";
import { PhoneHint } from "./PhoneHint";
import { statementLinkError, statementMessage } from "./share-messages";
import type { PhoneFix } from "./customer-links";

/**
 * Sends the customer his balance as of the statement's end date, with the link of his statement (T7-C: a public page, frozen now, that says
 * «كما في <today>»). The link shows the last 90 days up to today, so it goes only when the screen shows the default period (`linked`); with
 * a period of the user's choosing the text carries the figure alone, as before, and says so. The window opens inside the click and gets its
 * address when the link is ready; nothing is sent by itself.
 */
export function StatementSend({ companyId, customerId, linked: wantsLink, canLink, phone, name, total, date, phoneFix, template }: {
  companyId: string; customerId: string;
  /** the screen shows the default period: the link is the same statement, so it is sent too */
  linked: boolean;
  /** the member covers every branch (shell.allBranches): any other cannot make the statement link */
  canLink: boolean;
  phone: string | null; name: string; total: string; date: string;
  /** the company's own text (whatsapp_template.statement, nav round N4) */
  template?: string | null;
  /** how the user fixes a missing or wrong phone (nav round N1) */
  phoneFix?: PhoneFix;
}) {
  const t = useTranslations("sales.share");
  const te = useTranslations("errors");
  const ts = useTranslations("sales.statement");
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);
  const [fallback, setFallback] = useState<string | null>(null);
  const [note, setNote] = useState<string | null>(null);
  const state = phoneState(phone);
  const linked = wantsLink && canLink;

  async function send() {
    if (pending || state !== "ok") return;
    setError(null);
    setFallback(null);
    setNote(null);
    const win = openPending(); // before any await: the click's gesture is still alive
    let stale = false;
    setPending(true);
    try {
      let link: string | null = null;
      if (linked) {
        const res = await shareTokenAction({ companyId, docType: "customer_statement", docId: customerId }).catch((e: unknown) => { stale = isStaleActionError(e); return null; });
        if (!res) { win.close(); return setError(stale ? te("staleVersion") : t("failed")); }
        // the balance never fails to go out for want of a link: NOT_FOUND (a stale shell), VALIDATION_FAILED (a database not yet at the statement
        // migration) and RATE_LIMITED (the link limit, said in a line) send it as text, with no link
        const noLink = !res.ok && (res.code === "NOT_FOUND" || res.code === "VALIDATION_FAILED" || res.code === "RATE_LIMITED");
        if (!res.ok && res.code === "RATE_LIMITED") setNote(t("linkLimitedNote"));
        if (!res.ok && !noLink) { win.close(); return setError(statementLinkError(t, te, res)); }
        if (res.ok) link = `${window.location.origin}/share/${res.data.token}`;
      }
      const text = statementMessage({ template, texts: { balance: t("statementText"), linkLine: t("statementLinkLine") }, vars: { customer_name: name, total, date }, link });
      const wa = whatsappLink(phone, text);
      if (!wa) { win.close(); return setError(t("badPhone")); }
      if (!win.go(wa)) setFallback(wa);
    } finally {
      setPending(false);
    }
  }

  return (
    <>
      <ErrorAlert error={error} />
      {note ? <Text variant="meta">{note}</Text> : null}
      <Button type="button" pending={pending} pendingLabel={t("preparing")} disabled={state !== "ok"} onClick={() => void send()}>{ts("send")}</Button>
      <PhoneHint state={state} fix={phoneFix} />
      {!canLink ? <Text variant="meta">{t("noLinkNotice")}</Text> : linked ? null : <Text variant="meta">{t("statementRangeNote")}</Text>}
      {fallback ? <Link href={fallback}>{t("openWhatsapp")}</Link> : null}
    </>
  );
}
