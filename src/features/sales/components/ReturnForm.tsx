"use client";

import Decimal from "decimal.js";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { DataTable } from "@/components/ui/DataTable";
import { Form } from "@/components/ui/Form";
import { CellInput, Select } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { isRequestConflict, useRequestId } from "@/lib/hooks/useRequestId";
import { parseAmountInput } from "@/lib/money";
import type { CashBoxRef, InvoiceDetail } from "@/types/sales";
import { postReturnAction } from "../actions";
import { money, qty as fmtQty } from "./format";

type Method = "cash" | "bank" | "credit";

/** A return from a posted invoice: the quantity back per line and how the money goes back (cash, Bankak, or off the customer's account). */
export function ReturnForm({ companyId, inv, boxes }: { companyId: string; inv: InvoiceDetail; boxes: CashBoxRef[] }) {
  const t = useTranslations("sales.return");
  const router = useRouter();
  const form = useActionForm(postReturnAction);
  const requestIds = useRequestId();
  const busy = useRef(false);
  const ui = useUiMessages();
  const [sent, setSent] = useState(false);
  const [qtys, setQtys] = useState<Record<string, string>>({});
  const [method, setMethod] = useState<Method>(Number(inv.balanceDue) > 0 ? "credit" : "cash");
  const options = boxes.filter((b) => b.branchId === inv.branchId && b.currency === inv.currency && (method === "bank" ? b.kind === "bank" : b.kind === "cash"));
  const [box, setBox] = useState(options[0]?.id ?? "");
  const [problem, setProblem] = useState<string | null>(null);

  const picked = inv.lines.map((l) => ({ l, q: parseAmountInput(qtys[l.id] ?? "") })).filter((x) => x.q !== null && Number(x.q) > 0);
  // what the form shows; the server computes the exact share of discounts and tax and the refund follows it
  const total = picked.reduce((s, x) => s.add(new Decimal(x.l.lineTotal).div(x.l.qty).mul(x.q as string)), new Decimal(0)).toDecimalPlaces(2);

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    setProblem(null);
    if (picked.length === 0) return setProblem(t("none"));
    const body = {
      companyId, invoiceId: inv.id,
      lines: picked.map((x) => ({ originalLineId: x.l.id, qty: x.q as string })),
      refund: { method, amount: total.toFixed(2), ...(method !== "credit" && box ? { cashAccountId: box } : {}) },
    };
    busy.current = true;
    const res = await form.submit({ ...body, requestId: requestIds.forAttempt(JSON.stringify(body)) });
    busy.current = false;
    if (res?.ok) {
      requestIds.reset();
      setSent(true); // the edits are saved: leaving to the invoice is not a loss
      router.push(`/${companyId}/sales/invoices/${inv.id}`);
    } else if (isRequestConflict(res)) requestIds.reset();
  }

  return (
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={Object.values(qtys).some((q) => q.trim() !== "") && !form.pending && !sent} messages={ui.leave} />
      <Text>{t("intro")}</Text>
      {problem ? <Alert tone="error">{problem}</Alert> : null}
      {form.error ? <Alert tone="error">{form.error}</Alert> : null}
      <DataTable label={t("title", { number: inv.number ?? "" })} rows={inv.lines} rowKey={(l) => l.id} editable gridFrom="md" columns={[
        { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
        { key: "sold", header: t("sold"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtQty(l.qty)}</bdi> },
        { key: "qty", header: t("qty"), kind: "num", size: "s", cell: (l) => (
          <CellInput label={`${t("qty")} ${l.itemName}`} inputMode="decimal" dir="ltr" value={qtys[l.id] ?? ""}
            onChange={(e) => setQtys((q) => ({ ...q, [l.id]: e.target.value }))} />
        ) },
      ]} />
      <Card>
        <Stack>
          <Row>
            <Select label={t("refund")} value={method} onChange={(e) => { const m = e.target.value as Method; setMethod(m); setBox(boxes.find((b) => b.branchId === inv.branchId && b.currency === inv.currency && (m === "bank" ? b.kind === "bank" : b.kind === "cash"))?.id ?? ""); }}
              options={(["credit", "cash", "bank"] as Method[]).map((m) => ({ value: m, label: t(`methods.${m}`) }))} />
            {method !== "credit" ? <Select label={t("box")} value={box} onChange={(e) => setBox(e.target.value)} options={options.map((b) => ({ value: b.id, label: b.name }))} /> : null}
          </Row>
          <Text>{t("total")}: <bdi dir="ltr">{money(total.toString(), inv.currency)}</bdi></Text>
        </Stack>
      </Card>
      <Button variant="primary" type="submit" block pending={form.pending}>{t("submit")}</Button>
    </Form>
  );
}
