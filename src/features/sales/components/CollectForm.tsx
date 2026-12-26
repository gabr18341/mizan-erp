"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { Form } from "@/components/ui/Form";
import { CellCheckbox, CellInput, RadioGroup, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { usePlace } from "@/lib/hooks/usePlace";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import type { ArAgingItem, CashBoxRef } from "@/types/sales";
import { customerDebtsAction, postReceiptAction } from "../actions";
import { allocationPlan, collectBoxes, debtCap, debtKey, debtKind, expectedAmount, lineErrorsByKey, startAmount } from "./collect-model";
import type { PickedDebt } from "./collect-model";
import { day, money } from "./format";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { unitsToFixed } from "@/lib/money/decimal-text";

const unitsText = (u: bigint) => unitsToFixed(u, 2);
import { NO_SALES_ERRORS, salesErrorsOf } from "./sales-errors";
import type { SalesErrors } from "./sales-errors";
import { carryBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

type Mode = "invoices" | "pick" | "account";

/**
 * A payment from a customer (PRD 04 §7). The customer's open debts are listed (invoices, the opening balance, other earlier debts: report_ar_aging
 * items, N6) with their date, due date and what is still owed. The amount pays the oldest debt first, or the debts the user ticks (each line's
 * amount editable: named allocations, an invoice by its id and another debt by its debit_id; the rest stays «على الحساب» and goes to the oldest
 * debt), or stays on account whole. Ticked amounts always reconcile with the receipt amount before posting. A dollar customer paying into a
 * pound box pays his invoices only (S29): the form says so, offers neither choice, and after a refusal offers the exact amount the server named.
 */
function CollectFormBody({ companyId, debtors, boxes, place, initialCustomer, initialItems, back, canOpenReceipt = true }: {
  companyId: string; debtors: { id: string; label: string; currency: "SDG" | "USD"; code?: string; keywords?: string }[];
  boxes: CashBoxRef[];
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  initialCustomer?: string;
  /** the open debts of the customer chosen first (null = not readable); others are read when chosen */
  initialItems?: ArAgingItem[] | null;
  /** where the user came from to collect (a refused credit sale, the debts list): offered after the payment is recorded (nav round N1) */
  back?: string | null;
  /** the receipts are readable by this member (canReadReceipts): else no «افتح سند القبض» that would end on «no access» (review M5) */
  canOpenReceipt?: boolean;
}) {
  const t = useTranslations("sales.collect");
  const ts = useTranslations("sales.errors");
  const te = useTranslations("errors");
  const router = useRouter();
  const notify = useNotify();
  const form = useActionForm(postReceiptAction);
  const created = useFormCreated();
  const requestIds = useDocumentRequestId();
  const busy = useRef(false);
  const ui = useUiMessages();
  const at = usePlace(place);
  const first = debtors.some((d) => d.id === initialCustomer) ? (initialCustomer as string) : debtors[0]?.id ?? "";
  const [customerId, setCustomerId] = useState(first);
  const cur = debtors.find((d) => d.id === customerId)?.currency ?? "SDG";
  const usable = collectBoxes(boxes, cur);
  // the document branch's box, there the customer's currency before pounds (as a supplier payment)
  const own = usable.filter((b) => b.branchId === place.branchId);
  const boxOf = useSettledChoice((own.find((b) => b.currency === cur) ?? own[0])?.id ?? "");
  const box = boxOf.value;
  const boxCur = usable.find((b) => b.id === box)?.currency ?? cur;
  const invoicesOnly = cur === "USD" && boxCur === "SDG"; // S29
  const [mode, setMode] = useState<Mode>("invoices");
  const [amount, setAmount] = useState("");
  const [reference, setReference] = useState("");
  /** something was collected here: the way back to where he came from stays on the page */
  const [collected, setCollected] = useState(false);
  const [errors, setErrors] = useErrorState<SalesErrors>(NO_SALES_ERRORS);
  const [expected, setExpected] = useState<string | null>(null);
  const [items, setItems] = useState<{ customer: string; list: ArAgingItem[] | null | "loading" }>({ customer: first, list: initialItems === undefined ? null : initialItems });
  const [picked, setPicked] = useState<PickedDebt[]>([]);
  const [sentKeys, setSentKeys] = useState<string[]>([]);

  // the open debts of the chosen customer (read again after a payment)
  async function loadDebts(id: string) {
    const res = await customerDebtsAction({ companyId, customerId: id }).catch(() => null);
    setItems((cur) => (cur.customer === id ? { customer: id, list: res?.ok ? res.data : null } : cur));
  }

  // D6 (nav N3): a debt comes from a credit sale (or an opening balance); the way to make one
  if (debtors.length === 0) return <Alert tone="info" action={<FixLink fix={{ id: "newSale" }} />}>{t("noCustomers")}</Alert>;

  const debts = items.customer === customerId && Array.isArray(items.list) ? items.list : [];
  const picking = mode === "pick" && !invoicesOnly;
  const plan = allocationPlan(debts, picking ? picked : [], amount);
  const blocked = picking && (picked.length === 0 || plan.amount === "short" || plan.amount === "invalid" || Object.keys(plan.problems).length > 0);

  function edited() {
    setErrors(NO_SALES_ERRORS);
    setExpected(null);
  }

  function chooseCustomer(id: string) {
    edited();
    setPicked([]);
    setCustomerId(id);
    setItems({ customer: id, list: "loading" });
    void loadDebts(id);
    const next = collectBoxes(boxes, debtors.find((d) => d.id === id)?.currency ?? "SDG");
    // the last customer's box may not fit this one (a dollar box for a pound customer: cash_account_id/currency_mismatch); under a typed
    // amount no other box takes its place: the person chooses one
    if (!next.some((b) => b.id === boxOf.kept)) boxOf.refit(amount.trim() !== "");
  }

  function tick(d: ArAgingItem, on: boolean) {
    edited();
    boxOf.settle();
    const key = debtKey(d);
    setPicked((ps) => (on ? [...ps.filter((p) => p.key !== key), { key, amount: startAmount(d) }] : ps.filter((p) => p.key !== key)));
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current || blocked) return;
    edited();
    boxOf.settle();
    if (!box) return setErrors({ ...NO_SALES_ERRORS, fields: { cash_account_id: at.chooseBox } });
    const onAccount = mode === "account" && !invoicesOnly;
    const body = { companyId, customerId, cashAccountId: box, amount, reference: reference.trim() || undefined,
      ...(picking ? { allocations: plan.allocations } : onAccount ? { onAccount: true } : {}) };
    busy.current = true;
    setSentKeys(picking ? plan.keys : []);
    const res = await form.submit({ ...body, requestId: requestIds.get() });
    busy.current = false;
    if (res?.ok) {
      requestIds.reset();
      created(); // the next visit starts over: the customer of ?customer= (not the last one paid for), no old «تم» (T7-F)
      const r = res.data as { id?: string; number?: string; replayed?: boolean } | null;
      setCollected(true);
      const doc = { id: String(r?.id ?? r?.number ?? ""), label: String(r?.number ?? ""), href: typeof r?.id === "string" && canOpenReceipt ? carryBranch(`/${companyId}/sales/receipts/${r.id}`, window.location.search) : undefined };
      if (r?.replayed) notify.warning(te("recorded.again", { number: String(r.number ?? "") }), doc, { op: "again" });
      else notify.success(t("done", { number: String(r?.number ?? "") }), { doc });
      setAmount("");
      boxOf.release();
      setReference("");
      setPicked([]);
      void loadDebts(customerId);
      router.refresh();
      return;
    }
    if (requestIds.refused(res)) return;
    setExpected(expectedAmount(res));
    const mapped = res ? salesErrorsOf(ts, te, res, { currency: boxCur, shown: ["amount", "cash_account_id", "customer_id"] }) : NO_SALES_ERRORS; // a failed request: form.error says why
    setErrors(mapped);
  }

  // a server error on allocation line n belongs to the n-th debt sent (lineErrorsByKey); the screen's own checks come first
  const serverLines = lineErrorsByKey(sentKeys, errors.lines);
  const lineError = (d: ArAgingItem): string | undefined => {
    const key = debtKey(d);
    const own = picking ? plan.problems[key] : undefined;
    if (own) return own === "exceeds" ? t("lineExceeds", { open: money(unitsText(debtCap(d)), d.currency) }) : t("lineInvalid");
    return serverLines[key];
  };
  const debtName = (d: ArAgingItem) => {
    const k = debtKind(d);
    if (k === "invoice") return t("debt.invoice", { number: d.number ?? "—" });
    if (k === "opening") return d.reference ? t("debt.openingRef", { reference: d.reference }) : t("debt.opening");
    return t(`debt.${k}`, { number: d.entry_number ?? "—" });
  };

  return (
    <Card>
      <Form onSubmit={submit}>
        <LeaveGuard when={(amount.trim() !== "" || reference.trim() !== "" || picked.length > 0) && !form.pending} messages={ui.leave} />
        {collected && back ? <Actions><Button href={back}>{t("returnBack")}</Button></Actions> : null}
        <RecordedBefore answer={requestIds.earlier} list={canOpenReceipt ? `/${companyId}/sales/receipts` : undefined} open={canOpenReceipt ? (id) => `/${companyId}/sales/receipts/${id}` : undefined} />
        <ErrorAlert error={form.requestFailed && form.error ? form.error : null} />
        <ErrorAlert error={errors.form} refusal={errors.refusal} />
        <SearchSelect label={t("customer")} messages={ui.select} value={customerId} onChange={chooseCustomer} error={errors.fields.customer_id}
          options={debtors.map((d) => ({ value: d.id, label: d.label, hint: d.code, keywords: d.keywords }))} />
        <SearchSelect label={t("box")} messages={ui.select} value={box} onSame={boxOf.choose} placeholder={at.chooseBox} hint={at.boxHint(box, usable)} onChange={(v) => { edited(); boxOf.choose(v); }} error={errors.fields.cash_account_id}
          options={usable.map((b) => ({ value: b.id, label: at.label(`${b.name}${b.currency !== "SDG" ? ` (${b.currency})` : ""}`, b.branchId) }))} />
        {/* D7 (nav N3): no box in the customer's currency: the boxes page, back here after */}
        {usable.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "cash" }} />}>{t("noBox", { currency: cur })}</Alert> : null}
        <TextInput label={t("amount", { currency: boxCur })} inputMode="decimal" dir="ltr" autoComplete="off" value={amount} onChange={(e) => { edited(); boxOf.settle(); setAmount(e.target.value); }}
          error={errors.fields.amount ?? form.fields.amount ?? (picking && plan.amount === "invalid" ? t("amountCents") : undefined)} />
        {expected ? <Button type="button" onClick={() => { boxOf.settle(); setAmount(expected); edited(); }}>{t("useExpected", { amount: expected })}</Button> : null}
        {invoicesOnly ? <Alert tone="info">{t("invoicesOnly")}</Alert> : (
          <RadioGroup legend={t("modeLabel")} name="collect-mode" value={mode} onChange={(v) => { edited(); setMode(v as Mode); }}
            options={[{ value: "invoices", label: t("modeInvoices") }, { value: "pick", label: t("modePick") }, { value: "account", label: t("modeAccount") }]} />
        )}
        <Stack>
          <Heading>{t("debtsTitle")}</Heading>
          {items.list === "loading" ? <Text variant="meta">{t("debtsLoading")}</Text>
            : items.list === null ? <Text variant="meta">{t("debtsUnknown")}</Text>
            : debts.length === 0 ? <Text variant="meta">{t("debtsNone")}</Text> : (
              <DataTable label={t("debtsTitle")} rows={debts} rowKey={debtKey} editable={picking} gridFrom="md"
                rowError={(d) => lineError(d)} errorSummary={(n) => t("debtsErrors", { count: n })} columns={[
                  { key: "pick", header: t("pickColumn"), kind: "actions", hidden: !picking,
                    cell: (d) => <CellCheckbox label={t("pickDebt", { debt: debtName(d) })} checked={picked.some((p) => p.key === debtKey(d))} onChange={(on) => tick(d, on)} /> },
                  { key: "debt", header: t("debtColumn"), kind: "name", cell: (d) => debtName(d) },
                  { key: "date", header: t("dateColumn"), cell: (d) => <bdi dir="ltr">{day(d.doc_date)}</bdi> },
                  { key: "due", header: t("dueColumn"), cell: (d) => (d.due_date ? <bdi dir="ltr">{day(d.due_date)}</bdi> : t("noDue")) },
                  { key: "owed", header: t("owedColumn"), kind: "num", cell: (d) => <bdi dir="ltr">{money(String(d.owed), d.currency)}</bdi> },
                  { key: "pay", header: t("payColumn"), kind: "num", hidden: !picking, size: "m", cell: (d) => {
                    const p = picked.find((x) => x.key === debtKey(d));
                    return p ? <CellInput label={t("payDebt", { debt: debtName(d) })} value={p.amount} invalid={!!lineError(d)}
                      onChange={(e) => { edited(); setPicked((ps) => ps.map((x) => (x.key === p.key ? { ...x, amount: e.target.value } : x))); }} /> : "";
                  } },
                ]} />
            )}
          {picking ? (
            <Stack>
              <Text testId="collect-reconcile">{plan.rest === null
                ? t("assignedOnly", { assigned: money(plan.assigned, cur) })
                : t("reconcile", { assigned: money(plan.assigned, cur), rest: money(plan.rest, cur), amount: money(amount.trim() || "0", cur) })}</Text>
              {plan.amount === "short" ? (
                <Alert tone="warning" action={<Button type="button" variant="ghost" onClick={() => { edited(); boxOf.settle(); setAmount(plan.assigned.replace(/\.?0+$/, "")); }}>{t("useAssigned")}</Button>}>
                  {t("overAssigned", { assigned: money(plan.assigned, cur) })}
                </Alert>
              ) : null}
              {picked.length === 0 ? <Text variant="meta">{t("pickSome")}</Text> : null}
            </Stack>
          ) : null}
          {!invoicesOnly ? <Text variant="meta">{t("restRule")}</Text> : null}
        </Stack>
        <TextInput label={t("reference")} dir="ltr" autoComplete="off" maxLength={120} value={reference} onChange={(e) => setReference(e.target.value)} />
        <Actions><Button variant="primary" type="submit" block pending={form.pending} disabled={blocked || usable.length === 0}>{t("submit")}</Button></Actions>
      </Form>
    </Card>
  );
}

/** CollectForm that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). The amount was already emptied after a receipt; a refused one keeps what was typed. */
export function CollectForm(props: Parameters<typeof CollectFormBody>[0]) {
  return <FreshForm><CollectFormBody {...props} /></FreshForm>;
}
