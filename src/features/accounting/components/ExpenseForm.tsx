"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { AccountRow, CashAccountRow } from "@/types/accounting";
import { postExpenseAction } from "../actions";
import { expenseLabel } from "./expense-kinds";
import { attemptSignature, isRequestConflict, useRequestId } from "./request-id";

/**
 * «دفعت مصروف» for the merchant: amount, type and cash box. No accounting words; the expense voucher and its entry are
 * created behind the scenes (voucher_save_draft + voucher_post).
 */
export function ExpenseForm({
  companyId,
  boxes,
  kinds,
  payrollHint = null,
}: {
  companyId: string;
  boxes: CashAccountRow[];
  kinds: AccountRow[];
  /**
   * T005 Task 12 (H20): the company pays employees through a payroll. Choosing «أجور نقدية» (5214) then says to use the payroll for them
   * (never record a salary twice); `href` = the payroll page for a member who may open it, null = the sentence alone.
   */
  payrollHint?: { href: string | null } | null;
}) {
  const t = useTranslations("expense");
  const locale = useLocale();
  const router = useRouter();
  const form = useActionForm(postExpenseAction);
  const [saved, setSaved] = useState(false);
  const [draftId, setDraftId] = useState<string | undefined>();
  const [formKey, setFormKey] = useState(0);
  const requestId = useRequestId();
  const [boxId, setBoxId] = useState(boxes[0]?.id ?? "");
  const [kindId, setKindId] = useState(kinds[0]?.id ?? "");
  const wages = payrollHint !== null && kinds.find((k) => k.id === kindId)?.code === "5214";
  // the amount is in the chosen box's currency: the label says which (a USD box takes dollars)
  const currency = (boxes.find((b) => b.id === boxId) ?? boxes[0])?.currency ?? "SDG";

  // C29/C30 (nav N3): the page that adds them for the accountant, who does it for the others
  if (boxes.length === 0) return <Banner tone="warn" action={<FixLink fix={{ id: "cash" }} />}>{t("noBox")}</Banner>;
  if (kinds.length === 0) return <Banner tone="warn" action={<FixLink fix={{ id: "accounts" }} />}>{t("noKinds")}</Banner>;

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setSaved(false);
    const data = new FormData(e.currentTarget);
    const amount = String(data.get("amount") ?? "");
    const categoryAccountId = String(data.get("kind") ?? "");
    const cashAccountId = String(data.get("box") ?? "");
    const res = await form.submit({
      companyId,
      id: draftId,
      // the same key for a retry of the same expense (a lost response must not record it twice)
      requestId: requestId.forAttempt(attemptSignature({ amount, ids: [categoryAccountId, cashAccountId] })),
      amount,
      categoryAccountId,
      cashAccountId,
      notes: String(data.get("notes") ?? "").trim() || undefined,
    });
    if (res?.ok) {
      setSaved(true);
      setDraftId(undefined);
      requestId.reset();
      setFormKey((k) => k + 1);
      router.refresh();
    } else if (res && !res.ok) {
      const d = (res.detail as { draftId?: string } | undefined)?.draftId;
      if (d) setDraftId(d);
      if (isRequestConflict(res)) requestId.reset();
    }
  }

  return (
    <Card>
      <form key={formKey} onSubmit={onSubmit} className="mz-stack" noValidate>
        {form.error ? (
          <Banner tone="error" action={<FixLink refusal={form.refusal} />}>
            {/* this form has no date: the generic PERIOD_CLOSED text ("choose a date") would send the merchant nowhere */}
            {form.result && !form.result.ok && form.result.code === "PERIOD_CLOSED"
              ? t("periodClosed")
              : isRequestConflict(form.result) ? t("requestConflict") : form.error}
          </Banner>
        ) : null}
        {saved ? <Banner tone="info">{t("saved")}</Banner> : null}
        <Field
          label={`${t("amount")} (${t(`currency.${currency}`)})`}
          name="amount"
          inputMode="decimal"
          dir="ltr"
          autoComplete="off"
          required
          error={form.fields.amount}
        />
        <Field as="select" label={t("kind")} name="kind" required value={kindId} onChange={(e) => setKindId(e.target.value)} error={form.fields.categoryAccountId}>
          {kinds.map((k) => (
            <option key={k.id} value={k.id}>
              {expenseLabel(k, t, locale)}
            </option>
          ))}
        </Field>
        {wages ? (
          <Banner tone="info" action={payrollHint?.href ? <Button variant="ghost" href={payrollHint.href}>{t("payrollLink")}</Button> : undefined}>
            <span data-testid="expense-payroll-hint">{t("payrollHint")}</span>
          </Banner>
        ) : null}
        <Field as="select" label={t("box")} name="box" required value={boxId} onChange={(e) => setBoxId(e.target.value)}
          error={form.fields.cashAccountId}>
          {boxes.map((b) => (
            <option key={b.id} value={b.id}>
              {b.name}
              {b.currency !== "SDG" ? ` (${b.currency})` : ""}
            </option>
          ))}
        </Field>
        <Field label={t("notes")} name="notes" maxLength={500} error={form.fields.notes} />
        <Button variant="primary" type="submit" block disabled={form.pending}>
          {t("submit")}
        </Button>
      </form>
    </Card>
  );
}
