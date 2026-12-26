"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { useNegativeCash } from "@/components/NegativeCash";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { DataTable } from "@/components/ui/DataTable";
import { Form } from "@/components/ui/Form";
import { CellInput, Select } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import type { CashBoxRef, InvoiceDetail } from "@/types/sales";
import { postReturnAction } from "../actions";
import { day, money, qty as fmtQty } from "./format";
import { defaultRefundMethod } from "./open-amount";
import { asksBatches, refundTotal, returnLine, soldFromBatch } from "./return-model";
import type { ReturnEntry } from "./return-model";
import { NO_SALES_ERRORS, salesErrorsOf } from "./sales-errors";
import type { SalesErrors } from "./sales-errors";
import { carryBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

type Method = "cash" | "bank" | "credit";
const NO_ENTRY: ReturnEntry = { qty: "", batches: {} };

/**
 * A return from a posted invoice: the quantity back per line (per batch when the line was sold from several, M-2) and how the money
 * goes back (cash, Bankak, or off the customer's account). The refund method starts from what is still owed (sales_invoice_open); when
 * that cannot be read the user chooses (E4-C2). The server's codes are said on their line (E4-I2).
 */
function ReturnFormBody({ companyId, inv, boxes, rest = false, warehouses = [] }: {
  companyId: string; inv: InvoiceDetail; boxes: CashBoxRef[];
  /** T012 «ألغِ الباقي»: the same credit note, for goods that were never delivered; nothing comes back to a warehouse */
  rest?: boolean;
  /** T012: the active warehouses of the invoice's branch; with several, each line says where its goods come back to */
  warehouses?: { id: string; name: string }[];
}) {
  const t = useTranslations("sales.return");
  const tr = useTranslations("sales.returns");
  const ts = useTranslations("sales.errors");
  const te = useTranslations("errors");
  const router = useRouter();
  const notify = useNotify();
  const cash = useNegativeCash();
  const form = useActionForm(cash.ask(postReturnAction));
  const created = useFormCreated();
  const requestIds = useDocumentRequestId();
  const busy = useRef(false);
  const ui = useUiMessages();
  const [sent, setSent] = useState(false);
  // an invoice delivered later: only what was delivered comes back, and only what was not is cancelled (which starts at all of it)
  const lines = inv.lines.filter((l) => (rest ? !!l.delivery && l.delivery.remaining !== "0" : !l.delivery || l.delivery.delivered !== "0"));
  const later = inv.deliveryMode === "later";
  const [entries, setEntries] = useState<Record<string, ReturnEntry>>(() => (rest ? Object.fromEntries(lines.map((l) => [l.id, { qty: l.delivery!.remaining, batches: {} }])) : {}));
  const [places, setPlaces] = useState<Record<string, string>>({});
  const [touched, setTouched] = useState(false);
  const byBatch = (l: InvoiceDetail["lines"][number]) => !rest && asksBatches(l);
  const [method, setMethod] = useState<Method | "">(defaultRefundMethod(inv.openAmount));
  const boxesOf = (m: Method | "") => boxes.filter((b) => b.branchId === inv.branchId && b.currency === inv.currency && (m === "bank" ? b.kind === "bank" : b.kind === "cash"));
  const options = boxesOf(method);
  const [box, setBox] = useState(method && method !== "credit" ? options[0]?.id ?? "" : "");
  const [problem, setProblem] = useErrorState<string | null>(null);
  const [errors, setErrors] = useErrorState<SalesErrors>(NO_SALES_ERRORS);
  const [sentLines, setSentLines] = useState<string[]>([]);

  const picked = lines.flatMap((l) => {
    const x = returnLine(rest ? { ...l, batches: [] } : l, entries[l.id]);
    return x ? [{ ...x, ...(!rest && places[l.id] && places[l.id] !== l.warehouse?.id ? { warehouseId: places[l.id] } : {}) }] : [];
  });
  const total = refundTotal(inv.lines, picked);

  function edit(lineId: string, patch: Partial<ReturnEntry>) {
    setErrors(NO_SALES_ERRORS);
    setTouched(true);
    setEntries((all) => ({ ...all, [lineId]: { ...(all[lineId] ?? NO_ENTRY), ...patch } }));
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    setProblem(null);
    if (picked.length === 0) return setProblem(t(rest ? "restNone" : "none"));
    if (!method) return setProblem(t("chooseMethod"));
    const body = {
      companyId, invoiceId: inv.id,
      lines: picked,
      ...(rest ? { undelivered: true } : {}),
      refund: { method, amount: total, currency: inv.currency, ...(method !== "credit" && box ? { cashAccountId: box } : {}) },
    };
    busy.current = true;
    const res = await form.submit({ ...body, requestId: requestIds.get() });
    busy.current = false;
    setSentLines(picked.map((p) => p.originalLineId));
    if (res?.ok) {
      requestIds.reset();
      created(); // the return is posted: this invoice's return page opens empty next time, never the same lines under a new key (T7-F)
      setSent(true); // the edits are saved: leaving to the invoice is not a loss
      // the return's own document (nav round N4 item 3, B6): print it and send it on WhatsApp
      notify.success(tr(rest ? "savedUndelivered" : "saved"));
      const rid = (res.data as { id?: unknown } | null)?.id;
      router.push(carryBranch(typeof rid === "string" ? `/${companyId}/sales/returns/${rid}` : `/${companyId}/sales/invoices/${inv.id}`, window.location.search));
      return;
    }
    if (requestIds.refused(res)) return;
    const mapped = res ? salesErrorsOf(ts, te, res, { currency: inv.currency, shown: ["payments"] }) : NO_SALES_ERRORS; // a failed request: form.error says why
    setErrors(mapped);
  }

  // a line error names the n-th line SENT; the refund is the one payment
  const lineError = (lineId: string) => {
    const n = sentLines.indexOf(lineId);
    return n >= 0 ? errors.lines[n + 1] : undefined;
  };

  return (
    <>
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={(rest ? touched : picked.length > 0) && !form.pending && !sent} messages={ui.leave} />
      <Text>{t(rest ? "restIntro" : later ? "introLater" : "intro")}</Text>
      <ErrorAlert error={problem} />
      <RecordedBefore answer={requestIds.earlier} list={`/${companyId}/sales/returns`} open={(id) => `/${companyId}/sales/returns/${id}`} />
      <ErrorAlert error={form.requestFailed && form.error ? form.error : null} />
      <ErrorAlert error={errors.form} refusal={errors.refusal} />
      <DataTable label={t(rest ? "restTitle" : "title", { number: inv.number ?? "" })} rows={lines} rowKey={(l) => l.id} editable gridFrom="md"
        rowError={(l) => lineError(l.id)} errorSummary={ui.tableErrors} columns={[
        { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
        { key: "sold", header: t("sold"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtQty(l.qty)}</bdi> },
        { key: "delivered", header: t(rest ? "remaining" : "delivered"), kind: "num", hidden: !later, cell: (l) => (l.delivery ? <bdi dir="ltr">{fmtQty(rest ? l.delivery.remaining : l.delivery.delivered)}</bdi> : "—") },
        { key: "warehouse", header: t("warehouse"), size: "l", hidden: rest || warehouses.length < 2, cell: (l) => (l.warehouse ? (
          <Select label={`${t("warehouse")} ${l.itemName}`} labelHidden value={places[l.id] ?? l.warehouse.id} onChange={(e) => { const v = e.target.value; setErrors(NO_SALES_ERRORS); setPlaces((p) => ({ ...p, [l.id]: v })); }}
            options={[...(warehouses.some((w) => w.id === l.warehouse!.id) ? [] : [{ value: l.warehouse.id, label: l.warehouse.nameAr }]), ...warehouses.map((w) => ({ value: w.id, label: w.name }))]} />
        ) : "—") },
        { key: "qty", header: t(rest ? "restQty" : "qty"), kind: "num", size: "s", cell: (l) => (byBatch(l) ? (
          <Stack>
            {l.batches.map((b) => {
              const label = t("batchQty", { batch: b.batchNo ?? "—", expiry: b.expiry ? day(b.expiry) : "—", sold: fmtQty(soldFromBatch(b.baseQty, l.factor)) });
              return (
                <Stack key={b.batchId}>
                  <Text variant="meta">{label}</Text>
                  <CellInput label={`${t("qty")} ${l.itemName} — ${label}`} inputMode="decimal" dir="ltr" value={entries[l.id]?.batches[b.batchId] ?? ""}
                    onChange={(e) => edit(l.id, { batches: { ...(entries[l.id]?.batches ?? {}), [b.batchId]: e.target.value } })} />
                </Stack>
              );
            })}
          </Stack>
        ) : (
          <CellInput label={`${t(rest ? "restQty" : "qty")} ${l.itemName}`} inputMode="decimal" dir="ltr" value={entries[l.id]?.qty ?? ""}
            onChange={(e) => edit(l.id, { qty: e.target.value })} />
        )) },
      ]} />
      <Card>
        <Stack>
          <Row>
            <Select label={t("refund")} value={method} error={errors.payments[1] ?? errors.fields.payments}
              onChange={(e) => { const m = e.target.value as Method | ""; setErrors(NO_SALES_ERRORS); setMethod(m); setBox(m && m !== "credit" ? boxesOf(m)[0]?.id ?? "" : ""); }}
              options={[...(method === "" ? [{ value: "", label: t("chooseMethod") }] : []), ...(["credit", "cash", "bank"] as Method[]).map((m) => ({ value: m, label: t(`methods.${m}`) }))]} />
            {method && method !== "credit" ? <SearchSelect label={t("box")} messages={ui.select} value={box} onChange={setBox} options={options.map((b) => ({ value: b.id, label: b.name }))} /> : null}
          </Row>
          {/* E5 (nav N3): no box of the invoice's currency in its branch for this refund method: the boxes page, or who adds one */}
          {method && method !== "credit" && options.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "cash" }} />}>{t("noRefundBox")}</Alert> : null}
          {inv.openAmount === null ? <Text variant="meta">{t("openUnknown")}</Text> : null}
          <Text>{t(rest ? "restTotal" : "total")}: <bdi dir="ltr">{money(total, inv.currency)}</bdi></Text>
        </Stack>
      </Card>
      <Button variant="primary" type="submit" block pending={form.pending}>{t(rest ? "restSubmit" : "submit")}</Button>
    </Form>
    {cash.dialog}
    </>
  );
}

/** ReturnForm that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). A refused or failed return keeps the typed quantities. */
export function ReturnForm(props: Parameters<typeof ReturnFormBody>[0]) {
  return <FreshForm><ReturnFormBody {...props} /></FreshForm>;
}
