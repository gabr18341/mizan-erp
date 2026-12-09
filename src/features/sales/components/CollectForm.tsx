"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { Form } from "@/components/ui/Form";
import { Select, TextInput } from "@/components/ui/inputs";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { isRequestConflict, useRequestId } from "@/lib/hooks/useRequestId";
import type { CashBoxRef } from "@/types/sales";
import { postReceiptAction } from "../actions";

/** A payment from a customer (PRD 04 §7): oldest invoices first, the rest on his account. */
export function CollectForm({ companyId, debtors, boxes, initialCustomer }: {
  companyId: string; debtors: { id: string; label: string; currency: "SDG" | "USD" }[]; boxes: CashBoxRef[]; initialCustomer?: string;
}) {
  const t = useTranslations("sales.collect");
  const router = useRouter();
  const form = useActionForm(postReceiptAction);
  const requestIds = useRequestId();
  const busy = useRef(false);
  const ui = useUiMessages();
  const [customerId, setCustomerId] = useState(debtors.some((d) => d.id === initialCustomer) ? (initialCustomer as string) : debtors[0]?.id ?? "");
  const cur = debtors.find((d) => d.id === customerId)?.currency ?? "SDG";
  const usable = boxes.filter((b) => b.currency === cur || b.currency === "SDG");
  const [box, setBox] = useState(usable[0]?.id ?? "");
  const [amount, setAmount] = useState("");
  const [reference, setReference] = useState("");
  const [done, setDone] = useState<string | null>(null);

  if (debtors.length === 0) return <Alert tone="info">{t("noCustomers")}</Alert>;

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    setDone(null);
    const body = { companyId, customerId, cashAccountId: box, amount, reference: reference.trim() || undefined };
    busy.current = true;
    const res = await form.submit({ ...body, requestId: requestIds.forAttempt(JSON.stringify(body)) });
    busy.current = false;
    if (res?.ok) {
      requestIds.reset();
      setDone(t("done", { number: String((res.data as { number?: string } | null)?.number ?? "") }));
      setAmount("");
      setReference("");
      router.refresh();
    } else if (isRequestConflict(res)) requestIds.reset();
  }

  return (
    <Card>
      <Form onSubmit={submit}>
        <LeaveGuard when={(amount.trim() !== "" || reference.trim() !== "") && !form.pending} messages={ui.leave} />
        {done ? <Alert tone="success">{done}</Alert> : null}
        {form.error ? <Alert tone="error">{form.error}</Alert> : null}
        <Select label={t("customer")} value={customerId} onChange={(e) => setCustomerId(e.target.value)} options={debtors.map((d) => ({ value: d.id, label: d.label }))} />
        <Select label={t("box")} value={box} onChange={(e) => setBox(e.target.value)} options={usable.map((b) => ({ value: b.id, label: `${b.name}${b.currency !== "SDG" ? ` (${b.currency})` : ""}` }))} />
        <TextInput label={t("amount")} inputMode="decimal" dir="ltr" autoComplete="off" value={amount} onChange={(e) => setAmount(e.target.value)} error={form.fields.amount} />
        <TextInput label={t("reference")} dir="ltr" autoComplete="off" maxLength={120} value={reference} onChange={(e) => setReference(e.target.value)} />
        <Button variant="primary" type="submit" block pending={form.pending}>{t("submit")}</Button>
      </Form>
    </Card>
  );
}
