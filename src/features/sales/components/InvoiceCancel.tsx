"use client";

import { useTranslations } from "next-intl";
import { useRef, useState } from "react";
import type { ReactNode } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Text } from "@/components/ui/text";
import { isolated } from "@/features/inventory/components/stock/stock-format";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ActionResult } from "@/lib/actions/result";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { InvoiceDetail } from "@/types/sales";
import { cancelInvoiceAction } from "../actions";
import { blockMessage, cancelBlock, cancelErrors } from "./invoice-cancel-model";

/**
 * «ألغِ الفاتورة» of a posted office sale (sales.invoice.cancel), with a reason. What was paid leaves the box it came into, so the question of a balance
 * below zero comes over the dialog. A refusal stays in the open dialog and the reason with it. One cancelled meanwhile (or by this very press, its answer
 * lost) is no error: the page is read again and says who cancelled it.
 */
export function InvoiceCancel({ companyId, inv, returned, canCancelReceipt, warning }: {
  companyId: string; inv: Pick<InvoiceDetail, "id" | "number" | "deliveryMode" | "allocated" | "total" | "lines">;
  /** the total of its returns and credit notes */
  returned: string | null;
  /** cash.vouchers.post: he cancels the receipt himself */
  canCancelReceipt: boolean;
  /** what to know before it (a count posted after the sale) */
  warning?: ReactNode;
}) {
  const t = useTranslations("sales.invoice.cancel");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const cash = useNegativeCash();
  const busy = useRef(false);
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<{ form?: string; reason?: string; refusal: ActionResult<unknown> | null } | null>(null);
  const block = cancelBlock(inv, returned);
  const number = inv.number ?? "";

  async function cancel() {
    if (busy.current) return;
    busy.current = true;
    setPending(true);
    setError(null);
    let stale = false;
    const res = await cash.ask(cancelInvoiceAction)({ companyId, invoiceId: inv.id, reason: reason.trim() }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setPending(false);
    const gone = res && !res.ok && res.code === "DOCUMENT_NOT_DRAFT" && (res.detail as { status?: unknown } | undefined)?.status === "cancelled";
    if (res?.ok) notify.success(t("done"), { doc: ofThisPage(inv.id, number) });
    if (res?.ok || gone) { setOpen(false); refresh(); return; }
    setError(res ? { ...cancelErrors(t, te, res, inv, canCancelReceipt), refusal: res } : { form: te(stale ? "staleVersion" : "network"), refusal: null });
  }

  return (
    <>
      <Button variant="danger" pending={settling} onClick={() => { setError(null); setOpen(true); }}>{t("button")}</Button>
      <ConfirmDialog open={open} tone="danger" title={t("title", { number: isolated(number) })} description={t("warning")} onClose={() => setOpen(false)} onConfirm={() => void cancel()}
        confirmLabel={t("button")} cancelLabel={t("back")} pending={pending} stall={cash.dialog ? undefined : { message: ui.stalled }} confirmDisabled={block !== null}
        notices={block ? <Alert tone="warning"><span data-testid="invoice-cancel-block">{blockMessage(t, block, canCancelReceipt)}</span></Alert>
          : <><ErrorAlert error={error?.form} refusal={error?.refusal} testId="invoice-cancel-error" />{warning}</>}
        reason={block ? undefined : { label: t("reason"), value: reason, onChange: setReason, required: true, maxLength: 400, error: error?.reason }}>
        <Text>{t("detail")}</Text>
      </ConfirmDialog>
      {cash.dialog}
    </>
  );
}
