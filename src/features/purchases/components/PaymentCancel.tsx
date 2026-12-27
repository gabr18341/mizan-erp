"use client";

import { useTranslations } from "next-intl";
import { useRef, useState } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Actions, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { cancelVoucherAction } from "@/features/accounting/actions";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ActionResult } from "@/lib/actions/result";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { day } from "./format";
import { purchaseErrorsOf } from "./purchase-errors";

/**
 * «ألغِ السداد» of a posted supplier payment, with a reason: the voucher's own cancel (voucher_cancel, cash.vouchers.post), as in Accounts > Vouchers.
 * The money comes back to the box, so there is no question about a box below zero. One cancelled meanwhile is not an error: the page is read again and
 * says so.
 */
export function PaymentCancel({ companyId, voucherId, number }: { companyId: string; voucherId: string; number: string }) {
  const t = useTranslations("purchases.payments.cancel");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const busy = useRef(false);
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<{ text: string; refusal: ActionResult<unknown> | null } | null>(null);

  async function cancel() {
    if (busy.current) return;
    busy.current = true;
    setPending(true);
    setError(null);
    let stale = false;
    const res = await cancelVoucherAction({ companyId, voucherId, reason: reason.trim() }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setPending(false);
    setOpen(false);
    const gone = res && !res.ok && res.code === "DOCUMENT_NOT_DRAFT" && (res.detail as { status?: unknown } | undefined)?.status === "cancelled";
    if (res?.ok) notify.success(t("done"), { doc: ofThisPage(voucherId, number) });
    if (res?.ok || gone) { refresh(); return; }
    // the cancel is dated today and has no date to change: name the closed day and who opens it
    const closed = res && !res.ok && res.code === "PERIOD_CLOSED" ? (res.detail as { date?: unknown } | undefined)?.date : undefined;
    if (typeof closed === "string") { setError({ text: te("periodClosedDate", { date: day(closed) }), refusal: res ?? null }); return; }
    setError(res ? { text: purchaseErrorsOf(tp, te, res).form ?? te("UNKNOWN"), refusal: res } : { text: te(stale ? "staleVersion" : "network"), refusal: null });
  }

  return (
    <Stack>
      <ErrorAlert error={error?.text} refusal={error?.refusal} testId="payment-cancel-error" />
      <Actions><Button variant="danger" pending={settling} onClick={() => setOpen(true)}>{t("button")}</Button></Actions>
      <ConfirmDialog open={open} tone="danger" title={t("title")} description={t("warning")} onClose={() => setOpen(false)} onConfirm={() => void cancel()}
        confirmLabel={t("button")} cancelLabel={t("back")} pending={pending} stall={{ message: ui.stalled }} reason={{ label: t("reason"), value: reason, onChange: setReason, required: true, maxLength: 400 }}>
        <Text>{t("detail")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
