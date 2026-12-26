"use client";

import { useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useMemo, useRef, useState } from "react";
import type { FormEvent, SetStateAction } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { KpiCard } from "@/components/ui/KpiCard";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { hasEdits } from "@/components/ui/leave-guard-model";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { TextInput, Textarea } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Text } from "@/components/ui/text";
import { fetchLookup } from "@/features/inventory/components/lookup-client";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { LookupItem } from "@/types/inventory";
import type { CustomerRow, CustomerType, QuoteDetail, SaleTax } from "@/types/sales";
import { saveQuoteAction } from "../quote-actions";
import { money } from "./format";
import { customerOptions } from "./customer-options";
import { formCustomers, quoteErrorsOf } from "./quote-model";
import type { QuoteErrors } from "./quote-model";
import { applyListPrices, customerListId, saleFigures } from "./sale-model";
import type { SaleLine, TaxRef } from "./sale-model";
import { lineErrorsByKey, markRepriceFailed, repriceCodes, repriceLines } from "./sale-lines-model";
import { typedPriceProblem } from "./typed-price";
import { carryBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

// the item picker and the line grid: the sale's own editor (Task 7), fetched as a part of its own; the lines show read-only meanwhile
const SaleLinesEditor = lazyRetry(() => import("./SaleLinesEditor").then((m) => m.SaleLinesEditor));
const CustomerQuickAdd = lazyRetry(() => import("./CustomerQuickAdd").then((m) => m.CustomerQuickAdd));
/** The fields this form marks itself; any other refusal is said in the banner. */
const SHOWN = ["customer_id", "branch_id", "quote_date", "valid_until", "discount", "price_list_id", "notes", "customer_po_number"] as const;
const NONE: QuoteErrors = { form: null, fields: {}, lines: {}, payments: {}, expired: false };
let seq = 0;
const nextKey = () => `q${++seq}`;

export type QuoteFormBranch = { id: string; name: string };
export type QuoteFormList = { id: string; name: string; isDefault: boolean; isActive: boolean };

/**
 * A quote (عرض سعر, PRD 04 §3): its branch, customer (the cash customer by default, as the server), date and «صالح حتى», the lines with
 * the sale's editor and prices from the customer's list (a holder of pos.price.override may type a price or choose another list), a
 * discount and notes. «احفظ العرض» is sales_quote_save with a request id per content: a retry after a lost answer finds the same quote.
 * There is no stock and no batch: a quote moves nothing. A line may name the warehouse it will be sold from (T012); the others take the branch's at the conversion.
 */
function QuoteFormBody({ companyId, warehouses = [], branches, initialBranchId, customers, taxes, priceLists, usdRate, today, canOverridePrice, canManageCustomers = false, quote = null, ownCustomer = null, defaultCustomerType = "individual" }: {
  /** T012: every active warehouse, for the lines of a branch with several */
  warehouses?: { id: string; name: string; branchId: string }[];
  companyId: string; branches: QuoteFormBranch[]; initialBranchId: string | null; customers: CustomerRow[]; taxes: SaleTax[]; priceLists: QuoteFormList[];
  /** the dollar rate in force (null = none: a dollar-priced item has no price on a pound quote) */
  usdRate: string | null;
  /** today in the company's zone (the server's): the quote's default date */
  today: string;
  /** pos.price.override: the price is typed on the line and another price list may be chosen (the server refuses both otherwise) */
  canOverridePrice: boolean;
  canManageCustomers?: boolean;
  /** M5: the type a customer added here starts with (the company's activity: wholesale = company) */
  defaultCustomerType?: CustomerType;
  /** the quote being changed (draft or sent); null = a new one */
  quote?: QuoteDetail | null;
  /** the quote's own customer, active or not (a stopped one is not in `customers`): kept on the form, never switched silently */
  ownCustomer?: (CustomerRow & { isActive: boolean }) | null;
}) {
  const t = useTranslations("sales.quotes.form");
  const tsale = useTranslations("sales.sale");
  const tv = useTranslations("sales.quotes.view");
  const tq = useTranslations("sales.quotes.errors");
  const ts = useTranslations("sales.errors");
  const tc = useTranslations("sales.customers");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const router = useRouter();
  const notify = useNotify();
  const created = useFormCreated();
  const requestIds = useDocumentRequestId();
  const inFlight = useRef(false);
  const [pending, setPending] = useState(false);
  const [added, setAdded] = useState<CustomerRow[]>([]);
  // the quote's customer stays on the form even when stopped since (Task 9 fix round 1): the form says so and saves for no one silently
  const offered = useMemo(() => formCustomers(customers, ownCustomer), [customers, ownCustomer]);
  const allCustomers = useMemo(() => [...offered.list, ...added.filter((a) => !offered.list.some((c) => c.id === a.id))], [offered.list, added]);
  // memoized: the picker keeps the same options while the quote's lines change (their folded search text stays cached)
  const cashLabel = tsale("cashCustomer");
  const stoppedTag = t("stopped");
  const customerChoices = useMemo(
    () => customerOptions(allCustomers, { cashLabel, stopped: { id: offered.inactiveId, tag: stoppedTag } }),
    [allCustomers, cashLabel, offered.inactiveId, stoppedTag],
  );
  const [quickAdd, setQuickAdd] = useState(false);
  const addOnce = useCreateOnce();
  // a new quote follows the shell's branch until any edit (Next keeps this page alive); a saved one keeps its own
  const branchOf = useSettledChoice(quote?.branchId ?? (branches.some((b) => b.id === initialBranchId) ? initialBranchId as string : ""));
  const branchId = branchOf.value;
  const [customerId, setCustomerId] = useState(quote && allCustomers.some((c) => c.id === quote.customerId) ? quote.customerId
    : allCustomers.find((c) => c.isCash)?.id ?? allCustomers[0]?.id ?? "");
  const customer = allCustomers.find((c) => c.id === customerId);
  /** the quote's currency is the customer's (sales_quote_save takes it from him) */
  const currency = customer?.currency ?? "SDG";
  const fmt = (v: string) => money(v, currency);
  const ownList = customerListId(customer?.priceListId, priceLists) ?? null;
  const [listOverride, setListOverride] = useState(quote && quote.priceListId && quote.priceListId !== ownList && canOverridePrice ? quote.priceListId : "");
  const listId = (canOverridePrice && listOverride) || ownList;
  const [quoteDate, setQuoteDate] = useState(quote?.date ?? today);
  const [validUntil, setValidUntil] = useState(quote?.validUntil ?? "");
  const [discount, setDiscount] = useState(quote && Number(quote.discount) > 0 ? quote.discount : "");
  const [notes, setNotes] = useState(quote?.notes ?? "");
  /** T009: the number of the customer's own purchase order */
  const [po, setPo] = useState(quote?.customerPoNumber ?? "");
  const [lines, setLines] = useState<SaleLine[]>(() => (quote?.lines ?? []).map((l) => ({
    key: nextKey(), itemId: l.itemId, itemUnitId: l.itemUnitId, name: l.name, unitName: l.unitName, qty: l.qty, price: l.price, code: l.code, taxId: l.taxId, priceIssue: null, warehouseId: l.warehouseId ?? undefined,
  })));
  const [errors, setErrors] = useErrorState<QuoteErrors>(NONE);
  const [problem, setProblem] = useErrorState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [repricing, setRepricing] = useState(false);
  const [repriceFailed, setRepriceFailed] = useErrorState(false);
  const taxMap = useMemo(() => Object.fromEntries(taxes.map((x) => [x.id, { rate: x.rate, inclusive: x.inclusive, active: x.active } satisfies TaxRef])), [taxes]);
  const screenSig = JSON.stringify([branchId, customerId, listOverride, quoteDate, validUntil, discount, notes, po, lines.map((l) => [l.itemId, l.itemUnitId, l.qty, l.price, l.warehouseId])]);
  const [savedSig] = useState(screenSig);

  useEffect(() => {
    const warm = () => { SaleLinesEditor.preload(); };
    const id = window.setTimeout(warm, 1500);
    return () => window.clearTimeout(id);
  }, []);

  // a member with no open branch cannot make a quote: the owner opens one for him (who can is in the sentence)
  if (branches.length === 0) return <Alert tone="warning">{t("noBranch")}</Alert>;

  const figures = saleFigures(lines, { discount, taxes: taxMap });
  const noPriceLine = lines.find((_, i) => figures.problems.line[i + 1] === "noPrice");

  function edited() {
    branchOf.settle();
    setErrors(NONE);
    setProblem(null);
  }

  function editLines(next: SetStateAction<SaleLine[]>) {
    edited();
    setLines(next);
  }

  /** Every line priced again from `list` at `branch` (S21, branch prices). A failure marks every line, so nothing is saved at old prices. */
  async function reprice(list: string | null, cur: "SDG" | "USD", branch: string) {
    if (lines.length === 0 || !branch) return;
    setRepricing(true);
    setNotice(null);
    try {
      const found = new Map<string, LookupItem>();
      for (const code of repriceCodes(lines)) {
        const r = await fetchLookup(companyId, code, { branchId: branch, listId: list ?? undefined });
        if (!r.ok) throw new Error("lookup");
        for (const it of r.data.items) found.set(it.id, it);
      }
      const { changed, apply } = repriceLines(lines, found, { currency: cur, rate: usdRate });
      setLines(apply);
      setRepriceFailed(false);
      setNotice(changed > 0 ? tsale("repriced", { count: changed }) : null);
    } catch {
      setLines(markRepriceFailed);
      setRepriceFailed(true);
    } finally {
      setRepricing(false);
    }
  }

  function chooseCustomer(id: string, list: CustomerRow[] = allCustomers) {
    edited();
    setCustomerId(id);
    const chosen = list.find((c) => c.id === id);
    const nextCur = chosen?.currency ?? "SDG";
    const nextList = (canOverridePrice && listOverride) || customerListId(chosen?.priceListId, priceLists) || null;
    if (nextList !== listId || nextCur !== currency) void reprice(nextList, nextCur, branchId);
  }

  function chooseList(id: string) {
    edited();
    setListOverride(id);
    const nextList = id || ownList;
    if (nextList !== listId) void reprice(nextList, currency, branchId);
  }

  function chooseBranch(id: string) {
    edited();
    branchOf.choose(id);
    setLines((ls) => ls.map((l) => (l.warehouseId ? { ...l, warehouseId: undefined } : l))); // a warehouse belongs to its branch
    void reprice(listId, currency, id); // a branch may have its own prices
  }

  function customerAdded(c: CustomerRow, known?: boolean) {
    const list = [...allCustomers.filter((x) => x.id !== c.id), c];
    setAdded((a) => [...a.filter((x) => x.id !== c.id), c]);
    setQuickAdd(false);
    chooseCustomer(c.id, list);
    notify.success(tc(known ? "quick.chosen" : "quick.added", { name: c.name, doc: "quote" }), { key: "added" });
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (inFlight.current || repricing) return;
    setProblem(null);
    setNotice(null);
    if (offered.inactiveId && customerId === offered.inactiveId) return setProblem(t("customerInactive"));
    if (lines.length === 0) return setProblem(t("needLines"));
    if (canOverridePrice && lines.some((l) => typedPriceProblem(l.price) !== null)) return setProblem(t("fixLines"));
    if (Object.keys(figures.problems.line).length > 0) return setProblem(t("fixLines"));
    if (figures.problems.discount) return setProblem(ts(`discount.${figures.problems.discount}`));
    const body = {
      ...(quote ? { id: quote.id } : {}), branchId, customerId: customerId || undefined, currency, quoteDate: quoteDate || undefined,
      validUntil, ...(canOverridePrice && listOverride ? { priceListId: listOverride } : {}),
      discount: discount.trim() || undefined, notes: notes.trim() || undefined, customerPoNumber: po.trim() || undefined,
      lines: lines.map((l) => ({ itemId: l.itemId, itemUnitId: l.itemUnitId, qty: l.qty, unitPrice: l.price ?? "", ...(l.warehouseId ? { warehouseId: l.warehouseId } : {}) })),
    };
    inFlight.current = true;
    setPending(true);
    try {
      const res = await saveQuoteAction(companyId, { ...body, requestId: requestIds.get() });
      if (res.ok) {
        requestIds.reset();
        if (!quote) created(); // a new quote exists: «عرض سعر جديد» opens empty next time (T7-F); an edit is not a create
        const href = carryBranch(`/${companyId}/sales/quotes/${res.data.id}`, window.location.search);
        notify.success(tv("saved"), { doc: res.data.number ? { id: res.data.id, label: res.data.number, href } : undefined });
        router.push(href);
        return; // the button stays blocked while the page changes
      }
      if (requestIds.refused(res)) setErrors(NONE);
      else {
        // a price the list no longer has: the server's list price, and the user looks again (as the sale)
        const repriced = applyListPrices(lines, (res.detail as { errors?: Parameters<typeof applyListPrices>[1] } | undefined)?.errors ?? []);
        if (repriced.changed > 0) {
          setLines(repriced.lines);
          setNotice(tsale("listPricesApplied", { count: repriced.changed }));
        }
        setErrors(quoteErrorsOf(tq, ts, te, res, { currency, shown: SHOWN }));
      }
    } catch (err) {
      setErrors({ ...NONE, form: te(isStaleActionError(err) ? "staleVersion" : "network") });
    }
    inFlight.current = false;
    setPending(false);
  }

  const linesReadOnly = lines.length === 0 ? <Text variant="meta">{tsale("noLines")}</Text> : (
    <DataTable label={tsale("linesLabel")} rows={lines} rowKey={(l) => l.key} columns={[
      { key: "item", header: tsale("item"), kind: "name", cell: (l) => <bdi>{l.name} — {l.unitName}</bdi> },
      { key: "qty", header: tsale("qty"), kind: "num", cell: (l) => <bdi dir="ltr">{l.qty}</bdi> },
      { key: "price", header: tsale("price"), kind: "num", cell: (l) => (l.price === null ? "—" : <bdi dir="ltr">{fmt(l.price)}</bdi>) },
    ]} />
  );

  return (
    <>
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={(lines.length > 0 || notes.trim() !== "") && hasEdits(screenSig, savedSig, pending)} messages={ui.leave} />
      <ErrorAlert error={problem} />
      <RecordedBefore answer={requestIds.earlier} list={`/${companyId}/sales/quotes`} open={(id) => `/${companyId}/sales/quotes/${id}`} />
      <ErrorAlert error={errors.form} refusal={errors.refusal} />
      {notice ? <Alert tone="warning">{notice}</Alert> : null}
      <ErrorAlert error={repriceFailed ? tsale("repriceFailed") : null} action={<Button type="button" variant="ghost" disabled={repricing} onClick={() => void reprice(listId, currency, branchId)}>{tsale("repriceRetry")}</Button>} />
      <Card>
        <Stack>
          <Row>
            <SearchSelect label={t("branch")} messages={ui.select} value={branchId} onChange={chooseBranch} onSame={branchOf.choose} error={errors.fields.branch_id} disabled={repricing}
              options={branches.map((b) => ({ value: b.id, label: b.name }))} />
            <SearchSelect label={t("customer")} messages={ui.select} value={customerId} onChange={(v) => { chooseCustomer(v); }}
              error={errors.fields.customer_id} disabled={repricing}
              options={customerChoices} />
          </Row>
          {canManageCustomers ? (
            <Row><Button type="button" variant="ghost" icon="plus" disabled={repricing || pending} onClick={() => setQuickAdd(true)}>{tsale("addCustomer")}</Button></Row>
          ) : null}
          {offered.inactiveId && customerId === offered.inactiveId ? (
            <Alert tone="warning" action={<FixLink fix={{ id: "customer", recordId: offered.inactiveId }} />}>{t("customerInactive")}</Alert>
          ) : null}
          {currency === "USD" ? <Text variant="meta" testId="quote-usd">{t("usdQuote")}</Text> : null}
          <Row>
            <DateInput label={t("quoteDate")} value={quoteDate} onChange={(v) => { edited(); setQuoteDate(v); }} messages={ui.date} error={errors.fields.quote_date} />
            <DateInput label={t("validUntil")} hint={t("validUntilHint")} value={validUntil} onChange={(v) => { edited(); setValidUntil(v); }} messages={ui.date}
              min={quoteDate || undefined} error={errors.fields.valid_until} />
          </Row>
          {canOverridePrice ? (
            <SearchSelect label={t("priceList")} messages={ui.select} hint={t("priceListHint")} value={listOverride} onChange={chooseList} error={errors.fields.price_list_id}
              disabled={repricing}
              options={[{ value: "", label: t("customerList") }, ...priceLists.filter((l) => l.isActive).map((l) => ({ value: l.id, label: l.name }))]} />
          ) : null}
          {repricing ? <Text variant="meta">{tsale("repricing")}</Text> : null}
          {!usdRate && lines.some((l) => l.priceIssue === "noRate") ? (
            <Alert tone="warning" action={<FixLink fix={{ id: "rate" }} />}>{tsale("linesNeedRate")}</Alert>
          ) : null}
          {noPriceLine && !canOverridePrice ? (
            <Alert tone="warning" action={<FixLink fix={{ id: "itemPrice", recordId: noPriceLine.itemId }} />}>{tsale("lineNeedsPrice", { item: noPriceLine.name })}</Alert>
          ) : null}
          {Object.values(figures.problems.line).includes("taxInactive") ? (
            <Alert tone="warning" action={<FixLink fix={{ id: "taxes" }} />}>{tsale("lineProblem.taxInactive")}</Alert>
          ) : null}
          <SaleLinesEditor fallback={linesReadOnly} companyId={companyId} lines={lines} onChange={editLines} currency={currency} priceListId={listId}
            usdRate={usdRate} taxes={taxMap} canOverridePrice={canOverridePrice} warehouseId={null} lineWarehouses={warehouses.filter((w) => w.branchId === branchId)} defaultWarehouseLabel={t("lineWarehouseDefault")} errors={lineErrorsByKey(lines, errors.lines)}
            branchId={branchId || null} customerId={customerId} discount={discount} disabled={pending} />
          <Row>
            <TextInput label={t("discount")} hint={tsale("discountHint")} inputMode="decimal" dir="ltr" autoComplete="off" value={discount}
              onChange={(e) => { edited(); setDiscount(e.target.value); }}
              error={errors.fields.discount ?? (figures.problems.discount ? ts(`discount.${figures.problems.discount}`) : undefined)} />
          </Row>
          {figures.discountTotal !== "0.00" || figures.taxTotal !== "0.00" ? (
            <Text variant="meta" testId="quote-breakdown">
              {tsale("breakdown", { subtotal: fmt(figures.subtotal), discount: fmt(figures.discountTotal), tax: fmt(figures.taxTotal) })}
            </Text>
          ) : null}
          <KpiCard label={t("total")} value={fmt(figures.total)} testId="quote-total-figure" />
          <TextInput label={tsale("customerPoField")} maxLength={60} dir="auto" autoComplete="off" value={po} onChange={(e) => { edited(); setPo(e.target.value); }} error={errors.fields.customer_po_number} />
          <Textarea label={t("notes")} hint={t("notesHint")} value={notes} maxLength={400} onChange={(e) => { edited(); setNotes(e.target.value); }} error={errors.fields.notes} />
        </Stack>
      </Card>
      <Row>
        <Button type="submit" variant="primary" pending={pending} pendingLabel={t("saving")} disabled={repricing}>{t("save")}</Button>
      </Row>
    </Form>
    {/* outside the form: the dialog has a form of its own */}
    {canManageCustomers && quickAdd ? <CustomerQuickAdd companyId={companyId} once={addOnce} doc="quote" open onClose={() => setQuickAdd(false)} onAdded={customerAdded} defaultType={defaultCustomerType} /> : null}
    </>
  );
}

/** QuoteForm that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). A change to an existing quote, or a refused save, keeps the form as it is. */
export function QuoteForm(props: Parameters<typeof QuoteFormBody>[0]) {
  return <FreshForm><QuoteFormBody {...props} /></FreshForm>;
}
