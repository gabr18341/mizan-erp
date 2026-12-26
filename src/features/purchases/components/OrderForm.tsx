"use client";

import { useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { stopAtUnreadDate } from "@/components/ui/unread-date";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { CellInput, Select, Textarea } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { usePlace } from "@/lib/hooks/usePlace";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { startUnit } from "@/lib/inventory/start-unit";
import type { LookupItem } from "@/types/inventory";
import type { OrderDetail, SupplierRow } from "@/types/purchases";
import type { WarehouseRef } from "@/types/sales";
import { saveOrderAction } from "../actions";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf, recordFix } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { useItemSearch } from "./use-item-search";
import { badNumber, typed } from "../purchase-model";
import { carryBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

const SupplierQuickAdd = lazyRetry(() => import("./SupplierQuickAdd").then((m) => m.SupplierQuickAdd));

type Line = { key: string; itemId: string; itemCode: string; itemName: string; units: { unitId: string; name: string }[]; unitId: string; qty: string; unitCost: string };
let seq = 0;
const nextKey = () => `o${++seq}`;

/**
 * A purchase order (PRD 05 §3): supplier, receiving warehouse, expected date, items and quantities, an expected price per line (optional:
 * the supplier sets the real one) and a note the supplier sees on the shared page («يظهر للمورد», carry 3). Saved as a draft, or saved
 * and marked sent. A stopped supplier or warehouse is refused with the way to fix it (carry 3).
 */
function OrderFormBody({ companyId, suppliers: initialSuppliers, warehouses, defaultWarehouseId, place, today, canManageSuppliers, order, back }: {
  companyId: string; suppliers: SupplierRow[]; warehouses: WarehouseRef[];
  /** R42: where a NEW order is received (the shell's branch, else the main one); a saved order keeps its own */
  defaultWarehouseId: string;
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  today: string; canManageSuppliers: boolean; order?: OrderDetail | null; back?: string | null;
}) {
  const created = useFormCreated();
  const t = useTranslations("purchases.orders");
  const ti = useTranslations("purchases.invoice");
  const ts = useTranslations("purchases.suppliers");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const at = usePlace(place);
  const router = useRouter();
  const notify = useNotify();
  const ids = useDocumentRequestId();
  const busy = useRef(false);
  const [suppliers, setSuppliers] = useState(initialSuppliers);
  const [supplierId, setSupplierId] = useState(order?.supplierId ?? "");
  // null = not chosen yet: it follows the default until a choice or the first item (as in PurchaseInvoiceForm)
  const [pickedWarehouse, setWarehouseId] = useState<string | null>(order?.warehouseId ?? null);
  const wanted = pickedWarehouse ?? defaultWarehouseId;
  // an order whose warehouse was stopped since: an empty field to choose in (as in PurchaseInvoiceForm)
  const warehouseId = warehouses.some((w) => w.id === wanted) ? wanted : "";
  const [expected, setExpected] = useState(order?.expectedDate ?? "");
  const [notes, setNotes] = useState(order?.notes ?? "");
  const [lines, setLines] = useState<Line[]>(() => (order?.lines ?? []).map((l) => ({
    key: nextKey(), itemId: l.itemId, itemCode: l.itemCode, itemName: l.itemName, units: [{ unitId: l.unitId, name: l.unitName }], unitId: l.unitId,
    qty: String(l.qty), unitCost: l.unitCost === null ? "" : String(l.unitCost),
  })));
  const [errors, setErrors] = useErrorState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const [pending, setPending] = useState<"draft" | "sent" | null>(null);
  const [quickAdd, setQuickAdd] = useState(false);
  const addOnce = useCreateOnce();
  /** the supplier an earlier press of the quick add had recorded */
  const branchId = warehouses.find((w) => w.id === warehouseId)?.branchId ?? null;
  const supplier = suppliers.find((s) => s.id === supplierId) ?? null;

  const edited = () => setErrors(NO_PURCHASE_ERRORS);
  const patch = (key: string, p: Partial<Line>) => { edited(); setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...p } : l))); };
  function add(item: LookupItem) {
    edited();
    setWarehouseId(warehouseId);
    const unit = startUnit(item, "purchase");
    const same = lines.find((l) => l.itemId === item.id && l.unitId === unit?.unitId);
    if (same) return patch(same.key, { qty: String(Number(typed(same.qty) || "0") + 1) });
    setLines((ls) => [...ls, { key: nextKey(), itemId: item.id, itemCode: item.code, itemName: item.nameAr, units: item.units.map((u) => ({ unitId: u.unitId, name: u.nameAr })),
      unitId: unit?.unitId ?? "", qty: "1", unitCost: "" }]);
  }
  const finder = useItemSearch(companyId, branchId, add, { notFound: (code) => ti("notFound", { code }), failed: ti("lookupFailed") }, "purchase");

  async function save(status: "draft" | "sent") {
    if (busy.current) return;
    const local: PurchaseErrors = { ...NO_PURCHASE_ERRORS, fields: {}, lines: {} };
    if (!warehouseId) local.fields.warehouse_id = at.chooseWarehouse;
    if (!supplierId) local.fields.supplier_id = ti("field.supplier");
    if (lines.length === 0) local.form = ti("field.noLines");
    lines.forEach((l, i) => { if (!(Number(typed(l.qty)) > 0) || badNumber(l.unitCost)) local.lines[i + 1] = badNumber(l.unitCost) ? ti("field.cost") : ti("field.qty"); });
    if (local.form || Object.keys(local.fields).length || Object.keys(local.lines).length) return setErrors(local);
    const body = {
      ...(order ? { id: order.id } : {}), warehouseId, supplierId, expectedDate: expected || null, notes: notes.trim() || null, status,
      lines: lines.map((l) => ({ itemId: l.itemId, unitId: l.unitId, qty: typed(l.qty), ...(typed(l.unitCost) ? { unitCost: typed(l.unitCost) } : {}) })),
    };
    busy.current = true;
    setPending(status);
    let stale = false;
    const res = await saveOrderAction({ companyId, ...body, requestId: ids.get() }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    if (res?.ok) {
      ids.reset();
      created();
      notify.success(t("saved"));
      router.push(carryBranch(`/${companyId}/purchases/orders/${String((res.data as { id?: string } | null)?.id ?? "")}`, window.location.search));
      return;
    }
    setPending(null);
    if (ids.refused(res)) return;
    setErrors(res ? purchaseErrorsOf(tp, te, res, { shown: ["supplier_id", "warehouse_id", "expected_date", "notes"] }) : { ...NO_PURCHASE_ERRORS, form: te(stale ? "staleVersion" : "network") });
  }

  const fix = recordFix(errors.refusal, { supplierId });
  return (
    <>
    <Form onSubmit={(e: FormEvent<HTMLFormElement>) => { e.preventDefault(); void save("sent"); }} gap="lg">
      <LeaveGuard when={lines.length > 0 && pending === null} messages={ui.leave} />
      <RecordedBefore answer={ids.earlier} list={`/${companyId}/purchases/orders`} open={(id) => `/${companyId}/purchases/orders/${id}`} />
      <ErrorAlert error={errors.form} action={<FixLink fix={fix} refusal={fix ? null : errors.refusal} />} testId="purchase-error" />
      {supplier && !supplier.isActive ? <Alert tone="warning" action={<FixLink fix={{ id: "supplier", recordId: supplier.id }} />}>{ti("supplierStopped")}</Alert> : null}
      <Card>
        <Stack>
          <SearchSelect label={t("supplier")} options={suppliers.filter((s) => s.isActive || s.id === supplierId).map((s) => ({ value: s.id, label: s.name, hint: s.code }))}
            messages={ui.select} value={supplierId} placeholder={ti("supplierPick")} onChange={(v) => { edited(); setSupplierId(v); }} error={errors.fields.supplier_id} />
          {canManageSuppliers ? <Button type="button" variant="ghost" icon="plus" onClick={() => setQuickAdd(true)}>{ts("quickTitle")}</Button> : <Text variant="meta">{ts("whoCanAdd")}</Text>}
          <Select label={t("warehouse")} value={warehouseId} onChange={(e) => { edited(); setWarehouseId(e.target.value); }} error={errors.fields.warehouse_id}
            hint={at.warehouseHint(warehouseId, warehouses)}
            options={[...(warehouseId ? [] : [{ value: "", label: at.chooseWarehouse }]), ...warehouses.map((w) => ({ value: w.id, label: at.label(w.name, w.branchId) }))]} />
          {warehouses.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "warehouses" }} />}>{ti("noWarehouse")}</Alert> : null}
          <DateInput label={t("expected")} value={expected} onChange={(v) => { edited(); setExpected(v); }} messages={ui.date} min={order?.orderDate ?? today} error={errors.fields.expected_date} />
          <Textarea label={t("notes")} hint={t("notesHint")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={1000} error={errors.fields.notes} />
        </Stack>
      </Card>
      <Card>
        <Stack>
          <Heading>{t("items")}</Heading>
            <ItemPicker label={ti("itemSearch")} query={finder.query} onQueryChange={finder.search} options={finder.options} loading={finder.looking}
              loadingLabel={ti("searching")} emptyLabel={ti("noMatch")} countLabel={ui.pickerCount} hint={ti("itemSearchHint")} onPick={finder.pick} onEnter={finder.enter} disabled={!warehouseId} />
          {finder.note ? <Alert tone="warning">{finder.note}</Alert> : null}
          {lines.length === 0 ? <Text variant="meta">{ti("noLinesYet")}</Text> : (
            <DataTable label={t("items")} rows={lines} rowKey={(l) => l.key} editable gridFrom="md" rowError={(l) => errors.lines[lines.indexOf(l) + 1]} errorSummary={ui.tableErrors}
              rowAttrs={(l) => ({ "data-testid": `poline-${l.itemCode}` })} columns={[
                { key: "item", header: ti("item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
                { key: "unit", header: ti("unit"), size: "m", cell: (l) => (l.units.length > 1
                  ? <Select label={ti("unit")} value={l.unitId} onChange={(e) => patch(l.key, { unitId: e.target.value })} options={l.units.map((u) => ({ value: u.unitId, label: u.name }))} />
                  : l.units[0]?.name ?? "") },
                { key: "qty", header: ti("qty"), kind: "num", size: "s", cell: (l) => <CellInput label={ti("qtyOf", { item: l.itemName })} value={l.qty} inputMode="decimal" dir="ltr" onChange={(e) => patch(l.key, { qty: e.target.value })} /> },
                { key: "cost", header: t("expectedPrice"), kind: "num", size: "m", cell: (l) => <CellInput label={t("expectedPriceOf", { item: l.itemName })} value={l.unitCost} inputMode="decimal" dir="ltr"
                  placeholder="—" onChange={(e) => patch(l.key, { unitCost: e.target.value })} /> },
                { key: "remove", header: ti("remove"), kind: "actions", cell: (l) => <Button type="button" variant="ghost" icon="trash" onClick={() => setLines((ls) => ls.filter((x) => x.key !== l.key))}>{ti("remove")}</Button> },
              ]} />
          )}
          <Text variant="meta">{t("priceNote")}</Text>
        </Stack>
      </Card>
      <Actions>
        <Button variant="primary" type="submit" pending={pending === "sent"} disabled={pending !== null}>{t("saveSent")}</Button>
        <Button type="button" data-saves pending={pending === "draft"} disabled={pending !== null} onClick={() => { if (!stopAtUnreadDate()) void save("draft"); }}>{t("saveDraft")}</Button>
        {back ? <Button variant="ghost" href={back}>{ti("returnBack")}</Button> : null}
      </Actions>
    </Form>
      {/* final fix wave: the quick-add dialog holds a <form> of its own, so it is rendered after this form, never inside it: a nested
          <form> lost the «أضف واختره» submit (the dialog closed, the supplier was not chosen; e2e purchases.spec) */}
      {canManageSuppliers && quickAdd ? (
        <SupplierQuickAdd companyId={companyId} once={addOnce} open={quickAdd} onClose={() => setQuickAdd(false)}
          onAdded={(s, before) => { notify.saved(t("supplierAdded", { name: s.name }), !!before, { id: s.id, label: s.name, href: carryBranch(`/${companyId}/purchases/suppliers/${s.id}`, window.location.search) }); setSuppliers((xs) => [...xs, s]); setSupplierId(s.id); setQuickAdd(false); }} />
      ) : null}
    </>
  );
}

/** OrderForm that opens empty on the next visit after a successful create (FreshForm, final fix wave 2). */
export function OrderForm(props: Parameters<typeof OrderFormBody>[0]) {
  return <FreshForm><OrderFormBody {...props} /></FreshForm>;
}
