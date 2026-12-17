"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { List, ListItem } from "@/components/ui/List";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { CellInput, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { isRequestConflict, useRequestId } from "@/lib/hooks/useRequestId";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ActionResult } from "@/lib/actions/result";
import { parseUnits } from "@/lib/money/decimal-text";
import type { LookupItem } from "@/types/inventory";
import type { OrderDetail, PriceSuggestion, PurchaseInvoiceDetail, SupplierRow } from "@/types/purchases";
import type { CashBoxRef, SaleTax, WarehouseRef } from "@/types/sales";
import { confirmPurchaseAction, itemFlagsAction, orderLinesAction, savePurchaseDraftAction } from "../actions";
import { allocateByValue, centsText, fractionToPercent, lineAmounts, percentToFraction, sumLines, toBase } from "../purchase-model";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf, purchaseWarning, recordFix } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { useItemSearch } from "./use-item-search";
import { money } from "./format";

// fetched when first needed (the 200 KB budget of this route): the price suggestions after a post, the supplier dialog when opened
const PriceSuggestions = lazyRetry(() => import("./PriceSuggestions").then((m) => m.PriceSuggestions));
const SupplierQuickAdd = lazyRetry(() => import("./SupplierQuickAdd").then((m) => m.SupplierQuickAdd));

type Unit = { unitId: string; name: string; factor: string };
type Line = {
  key: string; itemId: string; itemCode: string; itemName: string; units: Unit[]; unitId: string; qty: string; unitCost: string;
  discount: string; taxId: string; batchNo: string; expiryDate: string; trackBatches: boolean | null; orderLineId?: string;
};
type Extra = { key: string; description: string; amount: string; paidBy: "cash" | "supplier"; cashAccountId: string };
type PayMode = "credit" | "paid" | "part";
type Posted = { id: string; number: string; suggestions: PriceSuggestion[]; warnings: string[]; replayed: boolean };

let seq = 0;
const nextKey = () => `l${++seq}`;
const SHOWN = ["supplier_id", "warehouse_id", "supplier_invoice_no", "invoice_date", "exchange_rate", "order_id"] as const;

/**
 * A purchase invoice (PRD 05 §4). `quick` is «اشتريت بضاعة» for the merchant on a phone: supplier, items by barcode, quantity, price and
 * «دفعت / آجل». `full` adds what the accountant needs: the supplier's invoice number and date, the rate (a USD supplier), a link to an
 * order, the line discount (typed as a PERCENT, stored as a fraction: carry 4), the tax, the batches, extra costs (transport, clearance:
 * SDG, allocated by line value, q2) and a draft. «رحّل» saves and posts as ONE idempotent step (Review Focus 2: two presses, one invoice);
 * after it the new costs and the sale price suggestions are shown, editable for a holder of inventory.prices.manage (hidden otherwise).
 */
export function PurchaseInvoiceForm({ companyId, mode, suppliers: initialSuppliers, warehouses, boxes, taxes, usdRate, today, can, draft, order, openOrders = [], initialSupplierId, back }: {
  companyId: string; mode: "quick" | "full"; suppliers: SupplierRow[]; warehouses: WarehouseRef[]; boxes: CashBoxRef[]; taxes: SaleTax[];
  /** today's USD rate (a back-dated invoice is posted at the rate of its date, Review Focus 1) */
  usdRate: string | null; today: string;
  can: { manageSuppliers: boolean; prices: boolean; itemsManage: boolean; rateOverride: boolean; openInvoice: boolean };
  /** a saved draft to continue */
  draft?: PurchaseInvoiceDetail | null;
  /** an order this invoice receives (opened from the order's «سجّل فاتورة المورد») */
  order?: OrderDetail | null;
  /** the open orders the full form may receive */
  openOrders?: { id: string; number: string; supplierId: string }[];
  initialSupplierId?: string; back?: string | null;
}) {
  const t = useTranslations("purchases.invoice");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const ts = useTranslations("purchases.suppliers");
  const ui = useUiMessages();
  const router = useRouter();
  const ids = useRequestId();
  const busy = useRef(false);
  const full = mode === "full";

  const [suppliers, setSuppliers] = useState(initialSuppliers);
  const [supplierId, setSupplierId] = useState(draft?.supplierId ?? order?.supplierId ?? (suppliers.some((s) => s.id === initialSupplierId) ? initialSupplierId! : ""));
  const supplier = suppliers.find((s) => s.id === supplierId) ?? null;
  const currency = supplier?.currency ?? draft?.currency ?? "SDG";
  const [warehouseId, setWarehouseId] = useState(draft?.warehouseId ?? order?.warehouseId ?? warehouses.find((w) => w.isDefaultSales)?.id ?? warehouses[0]?.id ?? "");
  const branchId = warehouses.find((w) => w.id === warehouseId)?.branchId ?? null;
  const [invoiceNo, setInvoiceNo] = useState(draft?.supplierInvoiceNo ?? "");
  const [invoiceDate, setInvoiceDate] = useState(draft?.invoiceDate ?? "");
  const [rate, setRate] = useState(draft?.exchangeRate !== null && draft?.exchangeRate !== undefined ? String(draft.exchangeRate) : "");
  const [orderId, setOrderId] = useState(draft?.orderId ?? order?.id ?? "");
  const [notes, setNotes] = useState(draft?.notes ?? "");
  const [lines, setLines] = useState<Line[]>(() => initialLines(draft, order));
  const [extras, setExtras] = useState<Extra[]>(() => (draft?.extraCosts ?? []).map((x) => ({ key: nextKey(), description: x.description ?? "", amount: String(x.amount), paidBy: x.paidBy, cashAccountId: x.cashAccountId ?? "" })));
  const draftPaid = draft?.draftPayments ?? [];
  const [payMode, setPayMode] = useState<PayMode>(draftPaid.length > 0 ? "part" : mode === "quick" ? "paid" : "credit");
  const [payBox, setPayBox] = useState(draftPaid[0]?.cash_account_id ?? "");
  const [payAmount, setPayAmount] = useState(draftPaid[0] ? String(draftPaid[0].amount) : "");
  const [reference, setReference] = useState(draftPaid[0]?.reference ?? "");
  const [errors, setErrors] = useState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const [pending, setPending] = useState<"post" | "draft" | null>(null);
  const [posted, setPosted] = useState<Posted | null>(null);
  const [draftId, setDraftId] = useState(draft?.id ?? "");
  const [quickAdd, setQuickAdd] = useState(false);

  const usableBoxes = boxes.filter((b) => (!branchId || b.branchId === branchId) && b.currency === currency);
  const sdgBoxes = boxes.filter((b) => (!branchId || b.branchId === branchId) && b.currency === "SDG");
  const box = usableBoxes.find((b) => b.id === payBox) ?? usableBoxes[0] ?? null;
  const taxOf = (id: string) => taxes.find((x) => x.id === id) ?? null;
  const amountsOf = (l: Line) => {
    const tax = l.taxId ? taxOf(l.taxId) : null;
    return lineAmounts(l.qty || "0", l.unitCost || "0", percentToFraction(l.discount) ?? "0", tax ? { rate: tax.rate, inclusive: tax.inclusive } : null);
  };
  const totals = sumLines(lines.map(amountsOf));
  const effectiveRate = currency === "USD" ? (rate.trim() || usdRate || "") : "1";
  const extraCents = extras.reduce((a, x) => a + (/^\d+(\.\d{1,2})?$/.test(x.amount.trim()) ? parseUnits(x.amount.trim(), 2) ?? BigInt(0) : BigInt(0)), BigInt(0));
  const shares = allocateByValue(lines.map((l) => toBase(amountsOf(l)?.net ?? BigInt(0), effectiveRate || "0") ?? BigInt(0)), extraCents);

  function edited() { setErrors(NO_PURCHASE_ERRORS); }
  const patch = (key: string, p: Partial<Line>) => { edited(); setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...p } : l))); };

  // ------------------------------------------------------------------ items: search, barcode (Enter), the batch flag
  async function add(item: LookupItem) {
    edited();
    const unit = item.units.find((u) => u.itemUnitId === item.matchedItemUnitId) ?? item.units.find((u) => Number(u.factor) === 1) ?? item.units[0];
    const same = lines.find((l) => l.itemId === item.id && l.unitId === unit?.unitId && !l.orderLineId);
    if (same) { patch(same.key, { qty: String(Number(same.qty || "0") + 1) }); return; }
    const key = nextKey();
    setLines((ls) => [...ls, {
      key, itemId: item.id, itemCode: item.code, itemName: item.nameAr, units: item.units.map((u) => ({ unitId: u.unitId, name: u.nameAr, factor: u.factor })),
      unitId: unit?.unitId ?? "", qty: "1", unitCost: "", discount: "", taxId: "", batchNo: "", expiryDate: "", trackBatches: null,
    }]);
    const flags = await itemFlagsAction({ companyId, itemIds: [item.id] }).catch(() => null);
    const tracked = flags?.ok ? flags.data.find((f) => f.id === item.id)?.trackBatches ?? false : false;
    setLines((ls) => ls.map((l) => (l.key === key ? { ...l, trackBatches: tracked } : l)));
  }
  const finder = useItemSearch(companyId, branchId, (it) => void add(it), { notFound: (code) => t("notFound", { code }), failed: t("lookupFailed") });

  async function chooseOrder(id: string) {
    setOrderId(id);
    edited();
    if (!id) return;
    const res = await orderLinesAction({ companyId, orderId: id }).catch(() => null);
    if (!res?.ok) { setErrors({ ...NO_PURCHASE_ERRORS, form: t("orderLoadFailed") }); return; }
    setLines(orderLines(res.data));
    setWarehouseId(res.data.warehouseId);
  }

  // ------------------------------------------------------------------ the payload
  function payments() {
    if (payMode === "credit" || !box) return [];
    const amount = payMode === "paid" ? centsText(totals.total) : payAmount.trim();
    return [{ method: box.kind === "bank" ? "bank" as const : "cash" as const, amount, cashAccountId: box.id, ...(reference.trim() ? { reference: reference.trim() } : {}) }];
  }
  function invoiceBody() {
    return {
      ...(draftId ? { id: draftId } : {}),
      warehouseId, supplierId,
      ...(invoiceNo.trim() ? { supplierInvoiceNo: invoiceNo.trim() } : {}),
      ...(invoiceDate ? { invoiceDate } : {}),
      ...(currency === "USD" && rate.trim() ? { exchangeRate: rate.trim() } : {}),
      ...(orderId ? { orderId } : {}),
      ...(notes.trim() ? { notes: notes.trim() } : {}),
      lines: lines.map((l) => ({
        itemId: l.itemId, unitId: l.unitId, qty: l.qty, unitCost: l.unitCost,
        ...(l.discount.trim() ? { discountPercent: l.discount.trim() } : {}), ...(l.taxId ? { taxId: l.taxId } : {}),
        ...(l.batchNo.trim() ? { batchNo: l.batchNo.trim() } : {}), ...(l.expiryDate ? { expiryDate: l.expiryDate } : {}),
        ...(l.orderLineId ? { orderLineId: l.orderLineId } : {}),
      })),
      extraCosts: extras.filter((x) => x.amount.trim() !== "").map((x) => ({
        ...(x.description.trim() ? { description: x.description.trim() } : {}), amount: x.amount.trim(), paidBy: x.paidBy, ...(x.paidBy === "cash" && x.cashAccountId ? { cashAccountId: x.cashAccountId } : {}),
      })),
      payments: payments(),
    };
  }

  /** The screen's own checks before anything is sent: a line without a price or a percent the column cannot hold says so on the line. */
  function localErrors(): PurchaseErrors | null {
    const out: PurchaseErrors = { ...NO_PURCHASE_ERRORS, fields: {}, lines: {} };
    if (!supplierId) out.fields.supplier_id = t("field.supplier");
    if (lines.length === 0) out.form = t("field.noLines");
    lines.forEach((l, i) => {
      const problems: string[] = [];
      if (!(Number(l.qty) > 0)) problems.push(t("field.qty"));
      if (l.unitCost.trim() === "" || !(Number(l.unitCost) >= 0)) problems.push(t("field.cost"));
      if (percentToFraction(l.discount) === null) problems.push(t("field.discount"));
      if (l.trackBatches && (!l.batchNo.trim() || !l.expiryDate)) problems.push(t("field.batch"));
      if (problems.length) out.lines[i + 1] = problems.join(" · ");
    });
    if (payMode === "part" && !(Number(payAmount) > 0)) out.fields.payment = t("field.payAmount");
    if (payMode !== "credit" && !box) out.fields.payment = t("noBox", { currency });
    return out.form || Object.keys(out.fields).length || Object.keys(out.lines).length ? out : null;
  }

  function failed(res: ActionResult<unknown> | undefined | null, stale = false) {
    if (!res) return setErrors({ ...NO_PURCHASE_ERRORS, form: te(stale ? "staleVersion" : "network") });
    if (isRequestConflict(res)) ids.reset();
    const names = new Map(lines.map((l) => [l.itemId, l.itemName]));
    setErrors(purchaseErrorsOf(tp, te, res, { currency, shown: SHOWN, itemName: (id) => names.get(id) }));
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    const local = localErrors();
    if (local) return setErrors(local);
    const body = invoiceBody();
    const sig = JSON.stringify(body);
    busy.current = true;
    setPending("post");
    let stale = false;
    const res = await confirmPurchaseAction({ companyId, invoice: { ...body, requestId: ids.forAttempt(sig) }, postRequestId: ids.forAttempt(`${sig}#post`) })
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    busy.current = false;
    setPending(null);
    if (res?.ok) {
      if (res.data.draftId) setDraftId(res.data.draftId);
      if (res.data.failed) return failed(res.data.failed);
      const p = (res.data.post ?? {}) as { id?: string; number?: string; price_suggestions?: PriceSuggestion[]; replayed?: boolean };
      ids.reset();
      setPosted({ id: String(p.id ?? res.data.draftId), number: String(p.number ?? ""), suggestions: Array.isArray(p.price_suggestions) ? p.price_suggestions : [],
        warnings: res.warnings.map((w) => purchaseWarning(tp, w)), replayed: p.replayed === true });
      router.refresh();
      return;
    }
    failed(res, stale);
  }

  async function saveDraft() {
    if (busy.current) return;
    const body = invoiceBody();
    busy.current = true;
    setPending("draft");
    let stale = false;
    const res = await savePurchaseDraftAction({ companyId, invoice: { ...body, requestId: ids.forAttempt(`${JSON.stringify(body)}#draft`) } })
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    busy.current = false;
    setPending(null);
    if (res?.ok) {
      ids.reset();
      const id = String((res.data as { id?: string } | null)?.id ?? "");
      router.push(`/${companyId}/purchases/invoices/${id}?saved=1`);
      return;
    }
    failed(res, stale);
  }

  // ------------------------------------------------------------------ after the post
  if (posted) {
    return (
      <Stack gap="lg">
        <Alert tone="success" action={<Actions>
          {can.openInvoice ? <Button variant="ghost" href={`/${companyId}/purchases/invoices/${posted.id}`}>{t("openInvoice")}</Button> : null}
          {back ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : null}
        </Actions>}>
          <span data-testid="purchase-posted">{posted.replayed ? t("postedAgain", { number: posted.number }) : t("posted", { number: posted.number })}</span>
        </Alert>
        {posted.warnings.map((w, i) => <Alert key={i} tone="warning">{w}</Alert>)}
        {can.prices && posted.suggestions.length > 0 ? (
          <PriceSuggestions companyId={companyId} suggestions={posted.suggestions} canEdit={can.itemsManage}
            names={new Map(lines.map((l) => [`${l.itemId}:${l.unitId}`, `${l.itemName} — ${l.units.find((u) => u.unitId === l.unitId)?.name ?? ""}`]))} />
        ) : null}
        <Actions>
          <Button variant="primary" icon="plus" onClick={() => { setPosted(null); setLines([]); setExtras([]); setDraftId(""); setInvoiceNo(""); setPayAmount(""); setReference(""); setOrderId(""); }}>
            {mode === "quick" ? t("another") : t("anotherFull")}
          </Button>
          <Button href={`/${companyId}/purchases/payables`}>{t("toPayables")}</Button>
        </Actions>
      </Stack>
    );
  }

  const supplierOptions = suppliers.filter((s) => s.isActive || s.id === supplierId).map((s) => ({ value: s.id, label: s.name, hint: s.code }));
  const lineError = (l: Line) => errors.lines[lines.indexOf(l) + 1];
  const unitName = (l: Line) => l.units.find((u) => u.unitId === l.unitId)?.name ?? "";
  const dirty = lines.length > 0 && !pending;

  return (
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={dirty} messages={ui.leave} />
      {errors.form ? (
        <Alert tone="error" action={<FixLink fix={recordFix(errors.refusal, { supplierId })} refusal={recordFix(errors.refusal, { supplierId }) ? null : errors.refusal} />}>
          <span data-testid="purchase-error">{errors.form}</span>
        </Alert>
      ) : null}
      {supplier && !supplier.isActive ? <Alert tone="warning" action={<FixLink fix={{ id: "supplier", recordId: supplier.id }} />}>{t("supplierStopped")}</Alert> : null}

      <Card>
        <Stack>
          <SearchSelect label={t("supplier")} options={supplierOptions} messages={ui.select} value={supplierId} placeholder={t("supplierPick")}
            onChange={(v) => { edited(); setSupplierId(v); if (!full) setOrderId(""); }} error={errors.fields.supplier_id} />
          {can.manageSuppliers
            ? <Button type="button" variant="ghost" icon="plus" onClick={() => setQuickAdd(true)}>{ts("quickTitle")}</Button>
            : <Text variant="meta">{ts("whoCanAdd")}</Text>}
          {suppliers.length === 0 && !can.manageSuppliers ? <Alert tone="info">{ts("none")}</Alert> : null}
          {warehouses.length > 1 || full ? (
            <Select label={t("warehouse")} value={warehouseId} onChange={(e) => { edited(); setWarehouseId(e.target.value); }} error={errors.fields.warehouse_id}
              options={warehouses.map((w) => ({ value: w.id, label: w.name }))} />
          ) : null}
          {warehouses.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "warehouses" }} />}>{t("noWarehouse")}</Alert> : null}
          {full ? (
            <>
              <Row>
                <TextInput label={t("supplierInvoiceNo")} value={invoiceNo} onChange={(e) => { edited(); setInvoiceNo(e.target.value); }} maxLength={60} dir="ltr"
                  autoComplete="off" hint={t("supplierInvoiceNoHint")} error={errors.fields.supplier_invoice_no} />
                <DateInput label={t("invoiceDate")} value={invoiceDate} onChange={(v) => { edited(); setInvoiceDate(v); }} messages={ui.date} max={today}
                  hint={t("invoiceDateHint")} error={errors.fields.invoice_date} />
              </Row>
              {currency === "USD" ? (
                <TextInput label={t("rate")} value={rate} onChange={(e) => { edited(); setRate(e.target.value); }} inputMode="decimal" dir="ltr" autoComplete="off"
                  disabled={!can.rateOverride} error={errors.fields.exchange_rate}
                  hint={can.rateOverride ? (usdRate ? t("rateHint", { rate: usdRate }) : t("rateNone")) : t("rateWho")} />
              ) : null}
            </>
          ) : null}
          {order ? <Text variant="meta">{t("fromOrder", { number: order.number })}</Text> : null}
          {/* an open order of the chosen supplier to receive: its lines fill the invoice */}
          {full && !order && supplierId && openOrders.some((o) => o.supplierId === supplierId) ? (
            <Select label={t("order")} value={orderId} onChange={(e) => void chooseOrder(e.target.value)} error={errors.fields.order_id}
              options={[{ value: "", label: t("noOrder") }, ...openOrders.filter((o) => o.supplierId === supplierId).map((o) => ({ value: o.id, label: o.number }))]} />
          ) : null}
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>{t("items")}</Heading>
            <ItemPicker label={t("itemSearch")} query={finder.query} onQueryChange={finder.search} options={finder.options} loading={finder.looking}
              loadingLabel={t("searching")} emptyLabel={t("noMatch")} countLabel={ui.pickerCount} hint={t("itemSearchHint")} onPick={finder.pick} onEnter={finder.enter} />
          {finder.note ? <Alert tone="warning">{finder.note}</Alert> : null}
          {lines.length === 0 ? <Text variant="meta">{t("noLinesYet")}</Text> : (
            <DataTable label={t("items")} rows={lines} rowKey={(l) => l.key} editable gridFrom="lg" rowError={lineError} errorSummary={ui.tableErrors}
              rowAttrs={(l) => ({ "data-testid": `pline-${l.itemCode}` })}
              columns={[
                { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
                { key: "unit", header: t("unit"), size: "m", cell: (l) => (l.units.length > 1 && !l.orderLineId
                  ? <Select label={t("unit")} value={l.unitId} onChange={(e) => patch(l.key, { unitId: e.target.value })} options={l.units.map((u) => ({ value: u.unitId, label: u.name }))} />
                  : unitName(l)) },
                { key: "qty", header: t("qty"), kind: "num", size: "s", cell: (l) => <CellInput label={t("qtyOf", { item: l.itemName })} value={l.qty} inputMode="decimal" dir="ltr"
                  onChange={(e) => patch(l.key, { qty: e.target.value })} /> },
                { key: "cost", header: t("price", { currency }), kind: "num", size: "m", cell: (l) => <CellInput label={t("priceOf", { item: l.itemName })} value={l.unitCost}
                  inputMode="decimal" dir="ltr" onChange={(e) => patch(l.key, { unitCost: e.target.value })} /> },
                { key: "discount", header: t("discount"), kind: "num", size: "s", hidden: !full, cell: (l) => <CellInput label={t("discountOf", { item: l.itemName })}
                  value={l.discount} inputMode="decimal" dir="ltr" placeholder="0" onChange={(e) => patch(l.key, { discount: e.target.value })} /> },
                { key: "tax", header: t("tax"), size: "m", hidden: !full || taxes.every((x) => !x.active), cell: (l) => <Select label={t("taxOf", { item: l.itemName })} value={l.taxId}
                  onChange={(e) => patch(l.key, { taxId: e.target.value })} options={[{ value: "", label: t("noTax") }, ...taxes.filter((x) => x.active || x.id === l.taxId).map((x) => ({ value: x.id, label: `${x.rate}%${x.inclusive ? ` ${t("inclusive")}` : ""}` }))]} /> },
                { key: "batch", header: t("batch"), size: "l", hidden: !lines.some((l) => l.trackBatches), cell: (l) => (l.trackBatches ? (
                  <Stack>
                    <CellInput label={t("batchOf", { item: l.itemName })} value={l.batchNo} dir="ltr" onChange={(e) => patch(l.key, { batchNo: e.target.value })} />
                    <CellInput label={t("expiryOf", { item: l.itemName })} type="date" value={l.expiryDate} dir="ltr" onChange={(e) => patch(l.key, { expiryDate: e.target.value })} />
                  </Stack>
                ) : "") },
                { key: "total", header: t("lineTotal"), kind: "num", cell: (l) => { const a = amountsOf(l); return <bdi dir="ltr">{a ? money(centsText(a.total), currency) : "—"}</bdi>; } },
                { key: "remove", header: t("remove"), kind: "actions", cell: (l) => <Button type="button" variant="ghost" icon="trash" onClick={() => { edited(); setLines((ls) => ls.filter((x) => x.key !== l.key)); }}>{t("remove")}</Button> },
              ]} />
          )}
          {lines.some((l) => l.discount.trim() !== "") ? <Text variant="meta">{t("discountNote")}</Text> : null}
        </Stack>
      </Card>

      {full ? (
        <Card>
          <Stack>
            <Heading>{t("extras")}</Heading>
            <Text variant="meta">{t("extrasIntro")}</Text>
            {extras.map((x, i) => (
              <Row key={x.key}>
                <TextInput label={t("extraDescription")} value={x.description} maxLength={200} onChange={(e) => setExtras((xs) => xs.map((y) => (y.key === x.key ? { ...y, description: e.target.value } : y)))} />
                <TextInput label={t("extraAmount")} value={x.amount} inputMode="decimal" dir="ltr" onChange={(e) => setExtras((xs) => xs.map((y) => (y.key === x.key ? { ...y, amount: e.target.value } : y)))} />
                <Select label={t("extraPaidBy")} value={x.paidBy} onChange={(e) => setExtras((xs) => xs.map((y) => (y.key === x.key ? { ...y, paidBy: e.target.value as Extra["paidBy"] } : y)))}
                  options={[{ value: "cash", label: t("extraCash") }, { value: "supplier", label: t("extraSupplier") }]} />
                {x.paidBy === "cash" ? (
                  <Select label={t("box")} value={x.cashAccountId} onChange={(e) => setExtras((xs) => xs.map((y) => (y.key === x.key ? { ...y, cashAccountId: e.target.value } : y)))}
                    options={[{ value: "", label: t("defaultBox") }, ...sdgBoxes.map((b) => ({ value: b.id, label: b.name }))]} />
                ) : null}
                <Button type="button" variant="ghost" icon="trash" onClick={() => setExtras((xs) => xs.filter((y) => y.key !== x.key))}>{t("removeExtra", { n: i + 1 })}</Button>
              </Row>
            ))}
            {extras.length < 20 ? <Button type="button" variant="ghost" icon="plus" onClick={() => setExtras((xs) => [...xs, { key: nextKey(), description: "", amount: "", paidBy: "cash", cashAccountId: "" }])}>{t("addExtra")}</Button> : null}
            {extraCents > BigInt(0) && lines.length > 0 ? (
              <List>
                {lines.map((l, i) => <ListItem key={l.key}>{t("shareOf", { item: l.itemName, amount: money(centsText(shares[i] ?? BigInt(0)), "SDG") })}</ListItem>)}
              </List>
            ) : null}
          </Stack>
        </Card>
      ) : null}

      <Card>
        <Stack>
          <Heading>{t("payment")}</Heading>
          <RadioGroup legend={t("payLegend")} name="pay-mode" value={payMode} onChange={(v) => { edited(); setPayMode(v as PayMode); }}
            options={[{ value: "paid", label: t("payPaid") }, { value: "credit", label: t("payCredit") }, ...(full ? [{ value: "part", label: t("payPart") }] : [])]} />
          {payMode !== "credit" ? (
            usableBoxes.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "cash" }} />}>{t("noBox", { currency })}</Alert> : (
              <Row>
                <Select label={t("box")} value={box?.id ?? ""} onChange={(e) => setPayBox(e.target.value)} options={usableBoxes.map((b) => ({ value: b.id, label: b.name }))} />
                {payMode === "part" ? <TextInput label={t("payAmount", { currency })} value={payAmount} onChange={(e) => setPayAmount(e.target.value)} inputMode="decimal" dir="ltr" error={errors.fields.payment} /> : null}
                {box?.kind === "bank" ? <TextInput label={t("reference")} value={reference} onChange={(e) => setReference(e.target.value)} maxLength={120} dir="ltr" /> : null}
              </Row>
            )
          ) : <Text variant="meta">{t("creditNote")}</Text>}
          {errors.fields.payment && payMode !== "part" ? <Alert tone="error">{errors.fields.payment}</Alert> : null}
          {full ? <TextInput label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={1000} /> : null}
        </Stack>
      </Card>

      <Card tone="ice">
        <Stack>
          <Row>
            <Text>{t("subtotal")}: <bdi dir="ltr">{money(centsText(totals.gross), currency)}</bdi></Text>
            {totals.discount > BigInt(0) ? <Text>{t("discountTotal")}: <bdi dir="ltr">{money(centsText(totals.discount), currency)}</bdi></Text> : null}
            {totals.tax > BigInt(0) ? <Text>{t("taxTotal")}: <bdi dir="ltr">{money(centsText(totals.tax), currency)}</bdi></Text> : null}
          </Row>
          <Text testId="purchase-total">{t("total")}: <strong><bdi dir="ltr">{money(centsText(totals.total), currency)}</bdi></strong></Text>
          {currency === "USD" && effectiveRate ? (
            <Text variant="meta">{t("inPounds", { amount: money(centsText(toBase(totals.total, effectiveRate) ?? BigInt(0)), "SDG"), rate: effectiveRate })}</Text>
          ) : currency === "USD" ? <Alert tone="warning" action={<FixLink fix={{ id: "rate" }} />}>{t("rateMissing")}</Alert> : null}
          {extraCents > BigInt(0) ? <Text variant="meta">{t("extrasTotal", { amount: money(centsText(extraCents), "SDG") })}</Text> : null}
        </Stack>
      </Card>

      <Actions>
        <Button variant="primary" type="submit" block pending={pending === "post"} pendingLabel={t("posting")} disabled={pending !== null || lines.length === 0 || !supplierId}>
          {full ? t("post") : t("postQuick")}
        </Button>
        {full ? <Button type="button" onClick={() => void saveDraft()} pending={pending === "draft"} disabled={pending !== null || lines.length === 0 || !supplierId}>{t("saveDraft")}</Button> : null}
        {back ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : null}
      </Actions>

      {can.manageSuppliers && quickAdd ? (
        <SupplierQuickAdd companyId={companyId} open={quickAdd} onClose={() => setQuickAdd(false)}
          onAdded={(s) => { setSuppliers((xs) => [...xs, s]); setSupplierId(s.id); setQuickAdd(false); }} />
      ) : null}
    </Form>
  );
}

function orderLines(o: OrderDetail): Line[] {
  return o.lines.filter((l) => l.receivedQty < l.qty).map((l) => ({
    key: nextKey(), itemId: l.itemId, itemCode: l.itemCode, itemName: l.itemName, units: [{ unitId: l.unitId, name: l.unitName, factor: String(l.factor) }], unitId: l.unitId,
    qty: String(Math.max(0, Number((l.qty - l.receivedQty).toFixed(6)))), unitCost: l.unitCost === null ? "" : String(l.unitCost), discount: "", taxId: "", batchNo: "",
    expiryDate: "", trackBatches: l.trackBatches, orderLineId: l.id,
  }));
}

function initialLines(draft: PurchaseInvoiceDetail | null | undefined, order: OrderDetail | null | undefined): Line[] {
  if (draft) {
    return draft.lines.map((l) => ({
      key: nextKey(), itemId: l.itemId, itemCode: l.itemCode, itemName: l.itemName, units: [{ unitId: l.unitId, name: l.unitName, factor: String(l.factor) }], unitId: l.unitId,
      qty: String(l.qty), unitCost: String(l.unitCost), discount: fractionToPercent(l.discount), taxId: l.taxId ?? "", batchNo: l.batchNo ?? "", expiryDate: l.expiryDate ?? "",
      trackBatches: l.trackBatches, orderLineId: l.orderLineId ?? undefined,
    }));
  }
  return order ? orderLines(order) : [];
}
