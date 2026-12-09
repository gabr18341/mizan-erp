"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FileInput } from "@/components/ui/FileInput";
import { Form } from "@/components/ui/Form";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { LineItemsGrid } from "@/components/ui/LineItemsGrid";
import { KpiCard } from "@/components/ui/KpiCard";
import { CellInput, Select, TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { useItemSearch } from "@/features/inventory/components/stock/doc-client";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { isRequestConflict, useRequestId } from "@/lib/hooks/useRequestId";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { LookupItem } from "@/types/inventory";
import type { CashBoxRef, CustomerRow, PaymentMethod, WarehouseRef } from "@/types/sales";
import { confirmSaleAction, uploadPaymentAttachmentAction } from "../actions";
import { ATTACHMENT_TYPES } from "../attachment";
import { money } from "./format";
import { addLine, boxesFor, isZeroAmount, lineTotal, paymentAmounts, remaining, saleTotal } from "./sale-model";
import type { SaleLine, SalePayment } from "./sale-model";

const METHODS: PaymentMethod[] = ["cash", "bank", "credit", "cash_usd"];
let seq = 0;
const nextKey = () => `k${++seq}`;

/**
 * The back-office sales invoice (PRD 04 §4): warehouse, customer, items (search or scan), several payments (cash, Bankak with its
 * transaction number and receipt image, credit, dollars) and ONE «اعتمد البيع» that saves and posts. A second press while the first is
 * in flight is ignored, and the request id makes a retry find the same invoice: one sale, never two.
 */
export function SaleForm({ companyId, warehouses, customers, boxes }: {
  companyId: string; warehouses: WarehouseRef[]; customers: CustomerRow[]; boxes: CashBoxRef[];
}) {
  const t = useTranslations("sales.sale");
  const tm = useTranslations("sales.methods");
  const ui = useUiMessages();
  const router = useRouter();
  const form = useActionForm(confirmSaleAction);
  const requestIds = useRequestId();
  const inFlight = useRef(false);
  const [locked, setLocked] = useState(false);
  const pickerInput = useRef<HTMLInputElement>(null);
  const sdgCustomers = customers.filter((c) => c.currency === "SDG");
  const [warehouseId, setWarehouseId] = useState(warehouses[0]?.id ?? "");
  const branchId = warehouses.find((w) => w.id === warehouseId)?.branchId ?? null;
  const [customerId, setCustomerId] = useState(sdgCustomers.find((c) => c.isCash)?.id ?? sdgCustomers[0]?.id ?? "");
  const [lines, setLines] = useState<SaleLine[]>([]);
  const [payments, setPayments] = useState<SalePayment[]>(() => [newPayment("cash", true)]);
  const [notes, setNotes] = useState("");
  const [problem, setProblem] = useState<string | null>(null);
  const [uploading, setUploading] = useState<string | null>(null);
  const [uploadError, setUploadError] = useState<string | null>(null);
  const search = useItemSearch(companyId, branchId);

  function newPayment(method: PaymentMethod, auto = false): SalePayment {
    return { key: nextKey(), method, amount: "", auto, cashAccountId: boxesFor(method, boxes, branchId)[0]?.id ?? "", reference: "", attachmentPath: null };
  }

  if (warehouses.length === 0) return <Alert tone="warning">{t("noWarehouse")}</Alert>;

  const total = saleTotal(lines);
  const amounts = paymentAmounts(payments, total);
  const left = remaining(payments, total);
  const customer = sdgCustomers.find((c) => c.id === customerId);

  function pick(item: LookupItem | null) {
    if (!item) return;
    const unit = item.units.find((u) => u.itemUnitId === item.matchedItemUnitId) ?? item.units.find((u) => u.factor === "1") ?? item.units[0];
    if (!unit) return;
    setLines((ls) => addLine(ls, { itemId: item.id, itemUnitId: unit.itemUnitId, name: item.nameAr, unitName: unit.nameAr, price: unit.price?.amount == null ? null : String(unit.price.amount) }, nextKey()));
    search.setQuery("");
  }

  function setPayment(key: string, patch: Partial<SalePayment>) {
    setPayments((ps) => ps.map((p) => {
      if (p.key !== key) return p;
      const next = { ...p, ...patch };
      if (patch.method && patch.method !== p.method) next.cashAccountId = boxesFor(patch.method, boxes, branchId)[0]?.id ?? "";
      return next;
    }));
  }

  async function attach(key: string, file: File) {
    setUploadError(null);
    if (!(ATTACHMENT_TYPES as readonly string[]).includes(file.type)) return setUploadError(t("attachmentFailed"));
    setUploading(key);
    const fd = new FormData();
    fd.set("companyId", companyId);
    fd.set("file", file);
    try {
      const res = await uploadPaymentAttachmentAction(fd);
      if (res.ok) setPayment(key, { attachmentPath: res.data.path });
      else setUploadError(t("attachmentFailed"));
    } catch {
      setUploadError(t("attachmentFailed"));
    } finally {
      setUploading(null);
    }
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (inFlight.current) return; // a double click: the first press is already on its way
    setProblem(null);
    if (lines.length === 0) return setProblem(t("needLines"));
    if (payments.some((p) => p.method === "credit") && (!customer || customer.isCash)) return setProblem(t("creditNeedsCustomer"));
    if (!isZeroAmount(left)) return setProblem(t("sumMismatch"));
    const body = {
      companyId, warehouseId, customerId: customerId || undefined, notes: notes.trim() || undefined,
      lines: lines.map((l) => ({ itemId: l.itemId, itemUnitId: l.itemUnitId, qty: l.qty, unitPrice: l.price ?? "" })),
      payments: payments.map((p, i) => ({
        method: p.method, amount: amounts[i],
        ...(p.method !== "credit" && p.cashAccountId ? { cashAccountId: p.cashAccountId } : {}),
        ...(p.method === "bank" && p.reference.trim() ? { reference: p.reference.trim() } : {}),
        ...(p.method === "bank" && p.attachmentPath ? { attachmentPath: p.attachmentPath } : {}),
      })).filter((p) => Number(p.amount) > 0),
    };
    inFlight.current = true;
    setLocked(true);
    try {
      const res = await form.submit({ ...body, requestId: requestIds.forAttempt(JSON.stringify(body)) });
      if (res?.ok) {
        requestIds.reset();
        router.push(`/${companyId}/sales/invoices/${res.data.id}?saved=1`);
        return; // keep the button blocked while the page changes
      }
      if (isRequestConflict(res)) requestIds.reset();
    } catch {
      // the error shows through form.error
    }
    inFlight.current = false;
    setLocked(false);
  }

  const pending = form.pending || locked;

  return (
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={(lines.length > 0 || notes.trim() !== "") && !pending} messages={ui.leave} />
      {problem ? <Alert tone="error">{problem}</Alert> : null}
      {form.error ? <Alert tone="error">{isRequestConflict(form.result) ? t("requestConflict") : form.error}</Alert> : null}
      <Card>
        <Stack>
          <Row>
            <Select label={t("warehouse")} value={warehouseId} onChange={(e) => { setWarehouseId(e.target.value); setLines([]); }}
              options={warehouses.map((w) => ({ value: w.id, label: `${w.name} (${w.code})` }))} />
            <Select label={t("customer")} value={customerId} onChange={(e) => setCustomerId(e.target.value)}
              options={sdgCustomers.map((c) => ({ value: c.id, label: c.isCash ? t("cashCustomer") : `${c.name} (${c.code})` }))} />
          </Row>
          <ItemPicker label={t("addItem")} hint={t("pickHint")} query={search.query} onQueryChange={search.setQuery} options={search.options}
            onPick={(o) => pick(search.byId(o.id))} onEnter={(code) => search.enter(code, pick)} loading={search.loading}
            loadingLabel={t("loading")} emptyLabel={t("noItem")} countLabel={ui.pickerCount} inputRef={pickerInput} />
          <LineItemsGrid
            label={t("linesLabel")}
            rows={lines}
            rowKey={(l) => l.key}
            emptyLabel={t("noLines")}
            onAdd={() => pickerInput.current?.focus()}
            addLabel={t("addItem")}
            onRemove={(l) => setLines((ls) => ls.filter((x) => x.key !== l.key))}
            removeLabel={(l) => t("remove", { item: l.name })}
            removeHeader={t("removeHeader")}
            addedMessage={ui.lineAdded}
            removedMessage={ui.lineRemoved}
            errorSummary={ui.tableErrors}
            rowErrors={(l) => (l.price === null ? t("noPrice") : undefined)}
            columns={[
              { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.name} — {l.unitName}</bdi> },
              { key: "qty", header: t("qty"), kind: "num", size: "s",
                cell: (l) => <CellInput label={`${t("qty")} ${l.name}`} inputMode="decimal" dir="ltr" value={l.qty}
                  onChange={(e) => setLines((ls) => ls.map((x) => (x.key === l.key ? { ...x, qty: e.target.value } : x)))} /> },
              { key: "price", header: t("price"), kind: "num", cell: (l) => (l.price === null ? "—" : <bdi dir="ltr">{money(l.price)}</bdi>) },
              { key: "total", header: t("lineTotal"), kind: "num", cell: (l) => <bdi dir="ltr">{money(lineTotal(l) ?? 0)}</bdi> },
            ]}
            totals={{ total: <bdi dir="ltr" data-testid="sale-total">{money(total)}</bdi> }}
          />
          <KpiCard label={t("total")} value={money(total)} testId="sale-total-figure" />
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>{t("paymentsTitle")}</Heading>
          {uploadError ? <Alert tone="error">{uploadError}</Alert> : null}
          {payments.map((p, i) => {
            const options = boxesFor(p.method, boxes, branchId);
            return (
              <Stack key={p.key}>
                <Row>
                  <Select label={t("method")} value={p.method} onChange={(e) => setPayment(p.key, { method: e.target.value as PaymentMethod })}
                    options={METHODS.map((m) => ({ value: m, label: tm(m) }))} />
                  <TextInput label={`${t("amount")}${p.method === "cash_usd" ? " (USD)" : ""}`} inputMode="decimal" dir="ltr" autoComplete="off"
                    value={amounts[i]} onChange={(e) => setPayment(p.key, { amount: e.target.value, auto: false })} />
                  {p.method !== "credit" ? (
                    <Select label={t("box")} value={p.cashAccountId} onChange={(e) => setPayment(p.key, { cashAccountId: e.target.value })}
                      options={options.map((b) => ({ value: b.id, label: b.name }))} />
                  ) : null}
                </Row>
                {p.method === "bank" ? (
                  <Row>
                    <TextInput label={t("reference")} dir="ltr" autoComplete="off" maxLength={120} value={p.reference}
                      onChange={(e) => setPayment(p.key, { reference: e.target.value })} />
                    <FileInput label={t("attachment")} buttonLabel={t("attachmentButton")} accept={ATTACHMENT_TYPES.join(",")}
                      loadingHint={t("attachmentUploading")} disabled={uploading !== null}
                      statusText={uploading === p.key ? t("attachmentUploading") : p.attachmentPath ? t("attachmentDone") : ""}
                      onFile={(f) => void attach(p.key, f)} />
                  </Row>
                ) : null}
                {payments.length > 1 ? (
                  <Button variant="ghost" type="button" onClick={() => setPayments((ps) => {
                    const rest = ps.filter((x) => x.key !== p.key);
                    return rest.some((x) => x.auto) ? rest : rest.map((x, j) => (j === 0 ? { ...x, auto: true } : x));
                  })}>{t("removePayment")}</Button>
                ) : null}
              </Stack>
            );
          })}
          <Button type="button" onClick={() => setPayments((ps) => [...ps, newPayment("bank")])}>{t("addPayment")}</Button>
          <Text testId="sale-remaining">{isZeroAmount(left) ? t("paidAll") : t("remaining", { amount: money(left) })}</Text>
          <TextInput label={t("notes")} maxLength={400} value={notes} onChange={(e) => setNotes(e.target.value)} />
        </Stack>
      </Card>

      <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("submitting")}>{t("submit")}</Button>
    </Form>
  );
}
