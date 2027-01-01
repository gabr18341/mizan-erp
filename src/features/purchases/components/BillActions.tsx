"use client";

// «ألغِ الفاتورة» of a supplier's bill for an import (T013 PR 4b), with a reason; and the picture kept with it.
import { useTranslations } from "next-intl";
import { useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { Text } from "@/components/ui/text";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { cancelImportExpenseAction, openBillAttachmentAction } from "../actions";
import { MaybeRecorded, useClaimRequests } from "./KeptRequests";
import { newExpenseErrorsOf, NO_NEW_EXPENSE_ERRORS } from "./new-expense-errors";
import type { NewExpenseErrors } from "./new-expense-errors";

/** `shown`: it stands, and nothing holds it. `known`: the request that cancelled it, so a lost answer needs no word any more. */
export function BillCancel({ companyId, expenseId, number, userId, shown, known }: { companyId: string; expenseId: string; number: string; userId: string | null; shown: boolean; known: string | null }) {
  const t = useTranslations("purchases.bill.cancel");
  const tl = useTranslations("purchases.newExpense");
  const tr = useTranslations("purchases.newExpense.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const notify = useNotify();
  const { refresh, settling } = useSettledRefresh();
  const requests = useClaimRequests(userId ? { companyId, invoiceId: "-", claimId: expenseId, what: "billCancel", userId } : null, known ? { [known]: number } : {});
  const [open, setOpen] = useState(false);
  const [typed, setTyped] = useState("");
  const [errors, setErrors] = useErrorState<NewExpenseErrors>(NO_NEW_EXPENSE_ERRORS);
  const reason = (requests.kept?.view as { reason?: string } | undefined)?.reason ?? typed;
  async function run() {
    setErrors(NO_NEW_EXPENSE_ERRORS);
    const was = await requests.send((requestId) => ({ companyId, expenseId, reason: reason.trim(), requestId }), { reason }, cancelImportExpenseAction);
    if (!was || was.said) return;
    const { res, stale } = was;
    const gone = res && !res.ok && res.code === "DOCUMENT_NOT_DRAFT";
    if (res?.ok || gone) {
      setOpen(false);
      if (res.ok) notify.success(t("done", { number }), { doc: ofThisPage(expenseId, number), testId: "bill-cancelled" });
      return refresh();
    }
    setErrors(stale ? { ...NO_NEW_EXPENSE_ERRORS, form: te("staleVersion") } : !res || res.code === "UNKNOWN" ? { ...NO_NEW_EXPENSE_ERRORS, form: t("lost") } : newExpenseErrorsOf(tr, te, res));
  }
  if (!shown && !(requests.lost && requests.recorded === null)) return null;
  return (
    <>
      {shown ? <Button variant="danger" pending={settling} onClick={() => setOpen(true)}>{t("button")}</Button> : null}
      {requests.recorded === null ? <MaybeRecorded distribution closed="lostBill" requests={requests} open={open} shown={shown} onForget={requests.forget} /> : null}
      <ConfirmDialog open={open} tone="danger" title={t("title", { number })} onClose={() => setOpen(false)} onConfirm={() => void run()} pending={requests.pending} stall={{ message: ui.stalled }} confirmLabel={t("button")} cancelLabel={tl("back")}
        reason={{ label: t("reason"), value: reason, onChange: (v) => { if (!requests.lost) setTyped(v); }, required: true, maxLength: 400, error: errors.fields.reason }} notices={<ErrorAlert error={errors.form} refusal={errors.refusal} />}>
        {requests.lost && errors.form !== t("lost") ? <Alert tone="warning">{t("lost")}</Alert> : null}
        <RecordedBefore answer={requests.earlier} />
        <Text>{t("warning")}</Text>
      </ConfirmDialog>
    </>
  );
}

/** «افتح صورة الإيصال»: a 60-second link, made when pressed; the picture is read only through the bill (RLS). */
export function BillImageLink({ companyId, expenseId }: { companyId: string; expenseId: string }) {
  const t = useTranslations("purchases.payments");
  const [pending, setPending] = useState(false);
  const [failed, setFailed] = useErrorState(false);
  async function open() {
    setPending(true);
    setFailed(false);
    const res = await openBillAttachmentAction({ companyId, expenseId }).catch(() => null);
    setPending(false);
    if (res?.ok) window.open(res.data.url, "_blank", "noopener"); else setFailed(true);
  }
  return <><Button variant="ghost" icon="eye" pending={pending} onClick={() => void open()}>{t("openImage")}</Button><ErrorAlert error={failed ? t("imageFailed") : null} /></>;
}
