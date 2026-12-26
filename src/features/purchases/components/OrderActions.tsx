"use client";

import { useTranslations } from "next-intl";
import { useRef, useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Actions, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { Text } from "@/components/ui/text";
import { shareTokenAction } from "@/features/sales/actions";
import { PrintInApp } from "@/features/sales/components/PrintInApp";
import { openPending } from "@/features/sales/components/wa-window";
import { printHref } from "@/lib/print/in-app";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { phoneState, whatsappLink } from "@/lib/whatsapp";
import type { OrderStatus } from "@/types/purchases";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { closeOrderAction, saveOrderAction } from "../actions";
import { purchaseMessage } from "./purchase-errors";

/**
 * A purchase order's actions (PRD 05 §3, P25): «أرسل للمورد على واتساب» makes the order's public link (no price on it, 20270120000003 G)
 * and opens WhatsApp with the supplier's number and a ready message; a draft then becomes «sent». «صفحة المورد» prints the supplier's
 * copy with the company's logo from its page inside the app: it makes no link. A supplier without a usable phone: «أضف الهاتف» on his card and back here. «أغلق» / «ألغِ» with a reason.
 */
export function OrderActions({ companyId, orderId, number, status, supplierName, phone, phoneHref, canWrite }: {
  companyId: string; orderId: string; number: string; status: OrderStatus; supplierName: string; phone: string | null;
  /** the supplier's card with the phone focused and the way back (null = the member may not edit suppliers: who can is said) */
  phoneHref: string | null; canWrite: boolean;
}) {
  const t = useTranslations("purchases.orders");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const ids = useDocumentRequestId();
  const busy = useRef(false);
  const [pending, setPending] = useState<"send" | "close" | null>(null);
  const [error, setError] = useErrorState<string | null>(null);
  const [fallback, setFallback] = useState<string | null>(null);
  const [confirm, setConfirm] = useState(false);
  const [reason, setReason] = useState("");
  const state = phoneState(phone);
  const open = status === "draft" || status === "sent" || status === "partly_received";

  async function link(): Promise<string | null> {
    const res = await shareTokenAction({ companyId, docType: "purchase_order", docId: orderId }).catch((e: unknown) => { if (isStaleActionError(e)) setError(te("staleVersion")); return null; });
    return res?.ok ? `${window.location.origin}/share/${res.data.token}` : null;
  }
  async function send() {
    if (pending || state !== "ok") return;
    setError(null);
    setFallback(null);
    const win = openPending();
    setPending("send");
    try {
      const url = await link();
      if (!url) { win.close(); setError((e) => e ?? t("shareFailed")); return; }
      const target = whatsappLink(phone, t("shareText", { supplier_name: supplierName, number, link: url }));
      if (!target) { win.close(); setError(t("badPhone")); return; }
      if (!win.go(target)) setFallback(target);
      // the order went to the supplier: a draft is now «sent» (the save is idempotent by its request id)
      if (status === "draft") {
        const saved = await saveOrderAction({ companyId, id: orderId, status: "sent", requestId: ids.get() }).catch(() => undefined);
        // the message went; the order still reads «مسودة» when its save failed (M-4): said, with the reason when there is one
        if (!saved?.ok) setError(`${t("markSentFailed")}${saved ? ` ${purchaseMessage(tp, te, saved) ?? ""}` : ""}`);
        else notify.success(t("markedSent"), { doc: ofThisPage(orderId, number) });
        refresh();
      }
    } finally {
      setPending(null);
    }
  }
  async function close() {
    if (busy.current) return;
    busy.current = true;
    setPending("close");
    const res = await closeOrderAction({ companyId, orderId, reason: reason.trim() }).catch(() => undefined);
    busy.current = false;
    setPending(null);
    setConfirm(false);
    if (res?.ok) { notify.success(t(status === "draft" ? "draftCancelled" : "closed"), { doc: ofThisPage(orderId, number) }); refresh(); return; }
    setError(res ? purchaseMessage(tp, te, res) : te("network"));
  }

  return (
    <Stack>
      <ErrorAlert error={error} />
      {state !== "ok" ? (
        <Alert tone="warning" action={phoneHref ? <Button variant="ghost" href={phoneHref}>{t("addPhone")}</Button> : undefined}>
          {state === "missing" ? t("noPhone") : t("badPhone")}{phoneHref ? "" : ` ${t("phoneWho")}`}
        </Alert>
      ) : null}
      <Actions>
        <Button variant="primary" icon="message" pending={pending === "send"} disabled={state !== "ok" || pending !== null} onClick={() => void send()}>{t("send")}</Button>
        <PrintInApp href={printHref(companyId, "purchase_order", orderId)} label={t("supplierPage")} icon="print" disabled={pending !== null} />
        {canWrite && open ? <Button variant="danger" pending={settling} disabled={pending !== null} onClick={() => setConfirm(true)}>{status === "draft" ? t("cancelDraft") : t("close")}</Button> : null}
      </Actions>
      <Text variant="meta">{t("shareNote")}</Text>
      {fallback ? <Link href={fallback}>{t("openWhatsapp")}</Link> : null}
      <ConfirmDialog open={confirm} tone={status === "draft" ? "danger" : "warning"} title={status === "draft" ? t("cancelDraftTitle") : t("closeTitle")}
        description={status === "draft" ? undefined : t("closeWarning")} onClose={() => setConfirm(false)} onConfirm={() => void close()}
        confirmLabel={status === "draft" ? t("cancelDraft") : t("close")} cancelLabel={c("cancel")} pending={pending === "close"}
        reason={status === "draft" ? undefined : { label: t("closeReason"), value: reason, onChange: setReason, required: true }}>
        <Text>{status === "draft" ? t("cancelDraftDetail") : t("closeDetail")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
