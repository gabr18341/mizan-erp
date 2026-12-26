"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FixLink } from "@/components/ui/FixLink";
import { Actions, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { cancelVoucherAction } from "@/features/accounting/actions";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ActionResult } from "@/lib/actions/result";
import { purchaseErrorsOf } from "./purchase-errors";

/**
 * «ألغِ السداد» of a posted supplier payment, with a reason: the voucher's own cancel (voucher_cancel, cash.vouchers.post), as in Accounts > Vouchers.
 * The money comes back to the box, so there is no question about a box below zero. One cancelled meanwhile is not an error: the page is read again and
 * says so.
 */
export function PaymentCancel({ companyId, voucherId }: { companyId: string; voucherId: string }) {
  const t = useTranslations("purchases.payments.cancel");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const router = useRouter();
  const busy = useRef(false);
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<{ text: string; refusal: ActionResult<unknown> | null } | null>(null);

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
    if (res?.ok || gone) { router.refresh(); return; }
    setError(res ? { text: purchaseErrorsOf(tp, te, res).form ?? te("UNKNOWN"), refusal: res } : { text: te(stale ? "staleVersion" : "network"), refusal: null });
  }

  return (
    <Stack>
      {error ? <Alert tone="error" action={<FixLink refusal={error.refusal} />}><span data-testid="payment-cancel-error">{error.text}</span></Alert> : null}
      <Actions><Button variant="danger" onClick={() => setOpen(true)}>{t("button")}</Button></Actions>
      <ConfirmDialog open={open} tone="danger" title={t("title")} description={t("warning")} onClose={() => setOpen(false)} onConfirm={() => void cancel()}
        confirmLabel={t("button")} cancelLabel={t("back")} pending={pending} reason={{ label: t("reason"), value: reason, onChange: setReason, required: true }}>
        <Text>{t("detail")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
