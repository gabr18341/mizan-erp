"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { Form } from "@/components/ui/Form";
import { RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { noteResult } from "@/lib/nav/fix-note";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { isRequestConflict, useRequestId } from "@/lib/hooks/useRequestId";
import type { CashBoxRef } from "@/types/sales";
import { postReceiptAction } from "../actions";
import { collectBoxes, expectedAmount } from "./collect-model";
import { NO_SALES_ERRORS, salesErrorsOf } from "./sales-errors";
import type { SalesErrors } from "./sales-errors";

/**
 * A payment from a customer (PRD 04 §7): oldest invoices first, or «على الحساب» (the whole amount stays on his account). A dollar
 * customer paying into a pound box pays his invoices only (S29): the form says so, offers no «on account», and after a refusal offers
 * the exact amount the server named. The box list follows the chosen customer (E4-I6).
 */
export function CollectForm({ companyId, debtors, boxes, initialCustomer, back }: {
  companyId: string; debtors: { id: string; label: string; currency: "SDG" | "USD" }[]; boxes: CashBoxRef[]; initialCustomer?: string;
  /** where the user came from to collect (a refused credit sale, the debts list): offered after the payment is recorded (nav round N1) */
  back?: string | null;
}) {
  const t = useTranslations("sales.collect");
  const ts = useTranslations("sales.errors");
  const te = useTranslations("errors");
  const router = useRouter();
  const form = useActionForm(postReceiptAction);
  const requestIds = useRequestId();
  const busy = useRef(false);
  const ui = useUiMessages();
  const [customerId, setCustomerId] = useState(debtors.some((d) => d.id === initialCustomer) ? (initialCustomer as string) : debtors[0]?.id ?? "");
  const cur = debtors.find((d) => d.id === customerId)?.currency ?? "SDG";
  const usable = collectBoxes(boxes, cur);
  const [box, setBox] = useState(usable[0]?.id ?? "");
  const boxCur = usable.find((b) => b.id === box)?.currency ?? "SDG";
  const invoicesOnly = cur === "USD" && boxCur === "SDG"; // S29
  const [mode, setMode] = useState<"invoices" | "account">("invoices");
  const [amount, setAmount] = useState("");
  const [reference, setReference] = useState("");
  const [done, setDone] = useState<string | null>(null);
  const [errors, setErrors] = useState<SalesErrors>(NO_SALES_ERRORS);
  const [expected, setExpected] = useState<string | null>(null);

  // D6 (nav N3): a debt comes from a credit sale (or an opening balance); the way to make one
  if (debtors.length === 0) return <Alert tone="info" action={<FixLink fix={{ id: "newSale" }} />}>{t("noCustomers")}</Alert>;

  function edited() {
    setErrors(NO_SALES_ERRORS);
    setExpected(null);
  }

  function chooseCustomer(id: string) {
    edited();
    setCustomerId(id);
    const next = collectBoxes(boxes, debtors.find((d) => d.id === id)?.currency ?? "SDG");
    // the box chosen for the last customer may not fit this one (a dollar box for a pound customer: cash_account_id/currency_mismatch)
    if (!next.some((b) => b.id === box)) setBox(next[0]?.id ?? "");
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    setDone(null);
    edited();
    const onAccount = mode === "account" && !invoicesOnly;
    const body = { companyId, customerId, cashAccountId: box, amount, reference: reference.trim() || undefined, ...(onAccount ? { onAccount: true } : {}) };
    busy.current = true;
    const res = await form.submit({ ...body, requestId: requestIds.forAttempt(JSON.stringify(body)) });
    busy.current = false;
    if (res?.ok) {
      requestIds.reset();
      setDone(t("done", { number: String((res.data as { number?: string } | null)?.number ?? "") }));
      setAmount("");
      setReference("");
      router.refresh();
      return;
    }
    if (isRequestConflict(res)) requestIds.reset();
    setExpected(expectedAmount(res));
    const mapped = res ? salesErrorsOf(ts, te, res, { currency: boxCur, shown: ["amount", "cash_account_id", "customer_id"] }) : NO_SALES_ERRORS; // a failed request: form.error says why
    noteResult(mapped.form, res); // its fix (a closed period…: nav N3)
    setErrors(mapped);
  }

  return (
    <Card>
      <Form onSubmit={submit}>
        <LeaveGuard when={(amount.trim() !== "" || reference.trim() !== "") && !form.pending} messages={ui.leave} />
        {done ? <Alert tone="success" action={back ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : undefined}>{done}</Alert> : null}
        {form.requestFailed && form.error ? <Alert tone="error">{form.error}</Alert> : null}
        {errors.form && errors.form !== te("VALIDATION_FAILED") ? <Alert tone="error" action={<FixLink message={errors.form} />}>{errors.form}</Alert> : null}
        <Select label={t("customer")} value={customerId} onChange={(e) => chooseCustomer(e.target.value)} error={errors.fields.customer_id}
          options={debtors.map((d) => ({ value: d.id, label: d.label }))} />
        <Select label={t("box")} value={box} onChange={(e) => { edited(); setBox(e.target.value); }} error={errors.fields.cash_account_id}
          options={usable.map((b) => ({ value: b.id, label: `${b.name}${b.currency !== "SDG" ? ` (${b.currency})` : ""}` }))} />
        {/* D7 (nav N3): no box in the customer's currency: the boxes page, back here after */}
        {usable.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "cash" }} />}>{t("noBox", { currency: cur })}</Alert> : null}
        {invoicesOnly ? <Alert tone="info">{t("invoicesOnly")}</Alert> : (
          <RadioGroup legend={t("modeLabel")} name="collect-mode" value={mode} onChange={(v) => { edited(); setMode(v as "invoices" | "account"); }}
            options={[{ value: "invoices", label: t("modeInvoices") }, { value: "account", label: t("modeAccount") }]} />
        )}
        <TextInput label={t("amount")} inputMode="decimal" dir="ltr" autoComplete="off" value={amount} onChange={(e) => { edited(); setAmount(e.target.value); }}
          error={errors.fields.amount ?? form.fields.amount} />
        {expected ? <Button type="button" onClick={() => { setAmount(expected); edited(); }}>{t("useExpected", { amount: expected })}</Button> : null}
        <TextInput label={t("reference")} dir="ltr" autoComplete="off" maxLength={120} value={reference} onChange={(e) => setReference(e.target.value)} />
        <Button variant="primary" type="submit" block pending={form.pending}>{t("submit")}</Button>
      </Form>
    </Card>
  );
}
