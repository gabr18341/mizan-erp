"use client";

import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { CellInput, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { usePlace } from "@/lib/hooks/usePlace";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { LookupItem } from "@/types/inventory";
import type { PurchaseInvoiceDetail, SupplierRow } from "@/types/purchases";
import type { SaleTax, WarehouseRef } from "@/types/sales";
import { itemBatchesAction, itemFlagsAction, postPurchaseReturnAction } from "../actions";
import { badNumber, returnWarehouses, returnableQty, returnedLine, typed } from "../purchase-model";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf, recordFix } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { useItemSearch } from "./use-item-search";
import { money, qty } from "./format";
import { carryBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

type Kind = "goods" | "price_credit";
type Batch = { id: string; batchNo: string; expiry: string | null; qty: number };
/** A line of a goods return WITHOUT an invoice: the item, its unit, the price the supplier credits and, for a batch item, the batch. */
type FreeLine = { key: number; itemId: string; itemCode: string; itemName: string; units: { unitId: string; name: string }[]; unitId: string; qty: string; unitCost: string;
  taxId: string; tracked: boolean | null; batches: Batch[]; batchId: string };
let seq = 0;

/**
 * A purchase return or a supplier credit note (PRD 05 §3, §8). Goods go back from an invoice's lines (the original price, batch and tax;
 * at most what is still returnable per line), or WITHOUT an invoice (fix round 1: the supplier, the warehouse, the items with the price
 * he credits and, for a batch item, the batch they leave from). A credit note is an amount without goods (a price reduction), on an
 * invoice or on the supplier's account. Neither can be undone (no reversal exists, owner decision): the confirmation says so first.
 * A return of a batch the sales already took part of is refused with the batch's figures and the item's page (Review Focus 3).
 */
function ReturnFormBody({ companyId, invoice, kind: initialKind, suppliers, branches, warehouses, defaultWarehouseId, defaultBranchId, place, taxes, back }: {
  companyId: string; invoice: PurchaseInvoiceDetail | null; kind: Kind; suppliers: SupplierRow[]; branches: { id: string; name: string }[];
  /** R42, for a return or credit note WITHOUT an invoice: the shell's branch, else the main one (an invoice's return stays in its branch) */
  defaultWarehouseId: string; defaultBranchId: string | null;
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  warehouses: WarehouseRef[]; taxes: SaleTax[]; back?: string | null;
}) {
  const created = useFormCreated();
  const t = useTranslations("purchases.returns");
  const ti = useTranslations("purchases.invoice");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const at = usePlace(place);
  const router = useRouter();
  const notify = useNotify();
  const ids = useDocumentRequestId();
  const busy = useRef(false);
  const [kind, setKind] = useState<Kind>(initialKind);
  const [qtys, setQtys] = useState<Record<string, string>>({});
  const [free, setFree] = useState<FreeLine[]>([]);
  const [amount, setAmount] = useState("");
  const [taxId, setTaxId] = useState("");
  const [supplierId, setSupplierId] = useState(invoice?.supplierId ?? "");
  // the branch of a credit note follows the default until a choice or its amount; the warehouse until a choice or the first item
  const branchOf = useSettledChoice(defaultBranchId ?? "");
  const branchId = branchOf.value;
  const [pickedWarehouse, setWarehouseId] = useState<string | null>(null);
  const warehouseId = pickedWarehouse ?? defaultWarehouseId;
  const [supplierRef, setSupplierRef] = useState("");
  const [notes, setNotes] = useState("");
  const [confirm, setConfirm] = useState(false);
  const [pending, setPending] = useState(false);
  const [errors, setErrors] = useErrorState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const cur = invoice?.currency ?? suppliers.find((s) => s.id === supplierId)?.currency ?? "SDG";
  const withoutInvoice = !invoice && kind === "goods";
  // T013: a return is of one warehouse, that of the goods on the screen; what was typed for the other stays for its own return
  const sources = invoice ? returnWarehouses(invoice) : [];
  const [pickedSource, setSource] = useState<string | null>(null);
  const source = sources.find((w) => w.id === pickedSource) ?? sources[0] ?? null;
  const here = (invoice?.lines ?? []).filter((l) => l.warehouseId === source?.id);
  // every typed number is read once through typed() (I-2)
  const picked = here.filter((l) => Number(typed(qtys[l.id])) > 0);
  const elsewhere = (invoice?.lines ?? []).filter((l) => l.warehouseId !== source?.id && Number(typed(qtys[l.id])) > 0).length;
  const whBranch = warehouses.find((w) => w.id === warehouseId)?.branchId ?? null;
  const sentCount = withoutInvoice ? free.length : picked.length;

  const patch = (key: number, p: Partial<FreeLine>) => { setErrors(NO_PURCHASE_ERRORS); setFree((ls) => ls.map((l) => (l.key === key ? { ...l, ...p } : l))); };
  async function addItem(item: LookupItem) {
    setErrors(NO_PURCHASE_ERRORS);
    setWarehouseId(warehouseId);
    const unit = item.units.find((u) => u.itemUnitId === item.matchedItemUnitId) ?? item.units.find((u) => Number(u.factor) === 1) ?? item.units[0];
    const key = ++seq;
    setFree((ls) => [...ls, { key, itemId: item.id, itemCode: item.code, itemName: item.nameAr, units: item.units.map((u) => ({ unitId: u.unitId, name: u.nameAr })),
      unitId: unit?.unitId ?? "", qty: "1", unitCost: "", taxId: "", tracked: null, batches: [], batchId: "" }]);
    const flags = await itemFlagsAction({ companyId, itemIds: [item.id] }).catch(() => null);
    const tracked = flags?.ok ? flags.data.find((f) => f.id === item.id)?.trackBatches ?? false : false;
    const batches = tracked && warehouseId ? await itemBatchesAction({ companyId, itemId: item.id, warehouseId }).catch(() => null) : null;
    const list = batches?.ok ? batches.data : [];
    setFree((ls) => ls.map((l) => (l.key === key ? { ...l, tracked, batches: list, batchId: list[0]?.id ?? "" } : l)));
  }
  const finder = useItemSearch(companyId, whBranch, (it) => void addItem(it), { notFound: (code) => ti("notFound", { code }), failed: ti("lookupFailed") });

  function body() {
    const common = { ...(supplierRef.trim() ? { supplierRef: supplierRef.trim() } : {}), ...(notes.trim() ? { notes: notes.trim() } : {}) };
    if (kind === "goods" && invoice) return { kind, invoiceId: invoice.id, ...(source ? { warehouseId: source.id } : {}), lines: picked.map((l) => ({ ...returnedLine(l.id), qty: typed(qtys[l.id]) })), ...common };
    if (kind === "goods") {
      return { kind, supplierId, warehouseId, ...common, lines: free.map((l) => ({ itemId: l.itemId, unitId: l.unitId, qty: typed(l.qty), unitCost: typed(l.unitCost),
        ...(l.taxId ? { taxId: l.taxId } : {}), ...(l.tracked && l.batchId ? { batchId: l.batchId } : {}) })) };
    }
    return { kind, ...(invoice ? { invoiceId: invoice.id } : { supplierId, branchId }), amount: typed(amount), ...(taxId ? { taxId } : {}), ...common };
  }

  function ask(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setErrors(NO_PURCHASE_ERRORS);
    branchOf.settle();
    if (!invoice && !supplierId) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { supplier_id: t("supplierRequired") } });
    if (withoutInvoice && !warehouseId) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { warehouse_id: at.chooseWarehouse } });
    if (kind === "goods" && invoice) {
      if (picked.length === 0) return setErrors({ ...NO_PURCHASE_ERRORS, form: t("pickSome") });
      const bad = here.map((l, i) => [i + 1, badNumber(qtys[l.id]) || Number(typed(qtys[l.id]) || 0) > returnableQty(l, invoice.returnedBase)] as const).filter(([, b]) => b);
      if (bad.length) return setErrors({ ...NO_PURCHASE_ERRORS, lines: Object.fromEntries(bad.map(([n]) => [n, t("overReturnable")])) });
    }
    if (withoutInvoice) {
      if (free.length === 0) return setErrors({ ...NO_PURCHASE_ERRORS, form: ti("field.noLines") });
      const lines: Record<number, string> = {};
      free.forEach((l, i) => {
        const p: string[] = [];
        if (!(Number(typed(l.qty)) > 0)) p.push(ti("field.qty"));
        if (typed(l.unitCost) === "" || !(Number(typed(l.unitCost)) >= 0)) p.push(ti("field.cost"));
        if (l.tracked && !l.batchId) p.push(t("batchRequired"));
        if (p.length) lines[i + 1] = p.join(" · ");
      });
      if (Object.keys(lines).length) return setErrors({ ...NO_PURCHASE_ERRORS, lines });
    }
    if (kind === "price_credit" && !(Number(typed(amount)) > 0)) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { amount: t("amountRequired") } });
    setConfirm(true);
  }

  async function post() {
    if (busy.current) return;
    const b = body();
    busy.current = true;
    setPending(true);
    let stale = false;
    const res = await postPurchaseReturnAction({ companyId, ...b, requestId: ids.get() }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setConfirm(false);
    if (res?.ok) {
      ids.reset();
      created();
      const d = res.data as { id?: string; number?: string } | null;
      notify.success(t("saved", { number: String(d?.number ?? "") }), { testId: "return-saved" });
      router.push(carryBranch(`/${companyId}/purchases/returns/${String(d?.id ?? "")}`, window.location.search));
      return;
    }
    setPending(false);
    if (ids.refused(res)) return;
    const names = new Map([...(invoice?.lines ?? []).map((l) => [l.itemId, l.itemName] as const), ...free.map((l) => [l.itemId, l.itemName] as const)]);
    const mapped = res ? purchaseErrorsOf(tp, te, res, { currency: cur, shown: ["amount", "supplier_id", "branch_id", ...(invoice ? [] : ["warehouse_id"]), "return_date"], itemName: (id) => names.get(id) })
      : { ...NO_PURCHASE_ERRORS, form: te(stale ? "staleVersion" : "network") };
    if (invoice && kind === "goods") {
      // a line's error: the n-th line SENT, shown on its row of the invoice
      const lines: Record<number, string> = {};
      for (const [n, text] of Object.entries(mapped.lines)) {
        const sent = picked[Number(n) - 1];
        const row = sent ? here.indexOf(sent) + 1 : 0;
        if (row > 0) lines[row] = text;
      }
      // only a page that names no warehouse is told so (`lines / stale`, which such a page can read); if the server ever says it here, it is said in full (ref 45)
      const both = res && !res.ok && ((res.detail as { errors?: { field?: string; code?: string; reason?: string }[] } | undefined)?.errors ?? []).some((e) => e.field === "lines" && e.code === "stale" && !e.reason);
      return setErrors({ ...mapped, ...(both ? { form: t("oneWarehouse") } : {}), lines });
    }
    setErrors(mapped);
  }

  const fix = recordFix(errors.refusal, { supplierId });
  return (
    <Form onSubmit={ask} gap="lg">
      <RecordedBefore answer={ids.earlier} list={`/${companyId}/purchases/returns`} open={(id) => `/${companyId}/purchases/returns/${id}`} />
      <ErrorAlert error={errors.form} action={<FixLink fix={fix} refusal={fix ? null : errors.refusal} />} testId="purchase-error" />
      <Card>
        <Stack>
          <RadioGroup legend={t("kindLegend")} name="return-kind" value={kind} onChange={(v) => { setErrors(NO_PURCHASE_ERRORS); setKind(v as Kind); }}
            options={[{ value: "goods", label: invoice ? t("kindName.goods") : t("goodsNoInvoice") }, { value: "price_credit", label: t("kindName.price_credit") }]} />
          {!invoice ? <Text variant="meta">{kind === "goods" ? t("goodsWithoutInvoice") : t("withoutInvoice")}</Text> : null}
          <Text variant="meta">{kind === "goods" ? (invoice ? t("goodsIntro") : t("goodsFreeIntro")) : t("creditIntro")}</Text>
          {!invoice ? (
            <>
              <SearchSelect label={t("supplier")} options={suppliers.map((s) => ({ value: s.id, label: s.name, hint: s.code }))} messages={ui.select} value={supplierId}
                onChange={(v) => { setErrors(NO_PURCHASE_ERRORS); setSupplierId(v); }} error={errors.fields.supplier_id} />
              {kind === "goods" ? (
                <Select label={t("warehouse")} value={warehouseId} onChange={(e) => { setWarehouseId(e.target.value); setFree([]); }} error={errors.fields.warehouse_id}
                  hint={free.length ? t("warehouseClears") : at.warehouseHint(warehouseId, warehouses)}
                  options={[...(warehouseId ? [] : [{ value: "", label: at.chooseWarehouse }]), ...warehouses.map((w) => ({ value: w.id, label: at.label(w.name, w.branchId) }))]} />
              ) : branches.length > 1 ? (
                <Select label={t("branch")} value={branchId} onChange={(e) => branchOf.choose(e.target.value)} options={branches.map((b) => ({ value: b.id, label: b.name }))} error={errors.fields.branch_id} />
              ) : null}
            </>
          ) : null}
          <TextInput label={t("supplierRef")} value={supplierRef} onChange={(e) => setSupplierRef(e.target.value)} maxLength={60} dir="ltr" hint={t("supplierRefHint")} />
        </Stack>
      </Card>
      {kind === "goods" && invoice ? (
        <Card>
          <Stack>
            <Heading>{t("lines")}</Heading>
            {invoice.receiptMode === "later" ? <Text variant="meta">{t(invoice.lines.length ? "onlyArrived" : "noneArrived")}</Text> : null}
            {sources.length > 1 ? (
              <>
                <RadioGroup legend={t("fromWarehouse")} name="return-warehouse" value={source?.id ?? ""} onChange={(v) => { setErrors(NO_PURCHASE_ERRORS); setSource(v); }} options={sources.map((w) => ({ value: w.id, label: w.name }))} />
                <Text variant="meta">{t(elsewhere > 0 ? "otherWarehouseTyped" : "eachWarehouse")}</Text>
              </>
            ) : null}
            <DataTable label={t("lines")} rows={here} rowKey={(l) => l.id} editable gridFrom="md" rowError={(l) => errors.lines[here.indexOf(l) + 1]}
              errorSummary={ui.tableErrors} rowAttrs={(l) => ({ "data-testid": `rline-${l.itemCode}` })} columns={[
                { key: "item", header: t("item"), kind: "name", cell: (l) => <><bdi>{l.itemName}</bdi>{l.batchNo ? <Text variant="meta">{t("batch", { batch: l.batchNo })}</Text> : null}</> },
                { key: "received", header: t("received"), kind: "num", cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
                { key: "left", header: t("returnable"), kind: "num", cell: (l) => <bdi dir="ltr">{qty(returnableQty(l, invoice.returnedBase))}</bdi> },
                { key: "price", header: t("price"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.unitCost, cur)}</bdi> },
                { key: "qty", header: t("qty"), kind: "num", size: "s", cell: (l) => (returnableQty(l, invoice.returnedBase) > 0
                  ? <CellInput label={t("qtyOf", { item: l.itemName })} value={qtys[l.id] ?? ""} inputMode="decimal" dir="ltr" placeholder="0"
                    onChange={(e) => { setErrors(NO_PURCHASE_ERRORS); setQtys((q) => ({ ...q, [l.id]: e.target.value })); }} />
                  : t("nothingLeft")) },
              ]} />
          </Stack>
        </Card>
      ) : null}
      {withoutInvoice ? (
        <Card>
          <Stack>
            <Heading>{t("lines")}</Heading>
            <ItemPicker label={ti("itemSearch")} query={finder.query} onQueryChange={finder.search} options={finder.options} loading={finder.looking}
              loadingLabel={ti("searching")} emptyLabel={ti("noMatch")} countLabel={ui.pickerCount} hint={ti("itemSearchHint")} onPick={finder.pick} onEnter={finder.enter}
              disabled={!warehouseId} />
            {finder.note ? <Alert tone="warning">{finder.note}</Alert> : null}
            {free.length === 0 ? <Text variant="meta">{ti("noLinesYet")}</Text> : (
              <DataTable label={t("lines")} rows={free} rowKey={(l) => String(l.key)} editable gridFrom="lg" rowError={(l) => errors.lines[free.indexOf(l) + 1]}
                errorSummary={ui.tableErrors} rowAttrs={(l) => ({ "data-testid": `rline-${l.itemCode}` })} columns={[
                  { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
                  { key: "unit", header: ti("unit"), size: "m", cell: (l) => (l.units.length > 1
                    ? <Select label={ti("unit")} value={l.unitId} onChange={(e) => patch(l.key, { unitId: e.target.value })} options={l.units.map((u) => ({ value: u.unitId, label: u.name }))} />
                    : l.units[0]?.name ?? "") },
                  { key: "qty", header: t("qty"), kind: "num", size: "s", cell: (l) => <CellInput label={t("qtyOf", { item: l.itemName })} value={l.qty} inputMode="decimal" dir="ltr"
                    onChange={(e) => patch(l.key, { qty: e.target.value })} /> },
                  { key: "cost", header: t("creditPrice", { currency: cur }), kind: "num", size: "m", cell: (l) => <CellInput label={t("creditPriceOf", { item: l.itemName })}
                    value={l.unitCost} inputMode="decimal" dir="ltr" onChange={(e) => patch(l.key, { unitCost: e.target.value })} /> },
                  { key: "tax", header: t("tax"), size: "m", hidden: taxes.every((x) => !x.active), cell: (l) => <Select label={t("taxOf", { item: l.itemName })} value={l.taxId}
                    onChange={(e) => patch(l.key, { taxId: e.target.value })} options={[{ value: "", label: t("noTax") }, ...taxes.filter((x) => x.active).map((x) => ({ value: x.id, label: `${x.rate}%${x.inclusive ? ` ${t("inclusive")}` : ""}` }))]} /> },
                  { key: "batch", header: t("batchColumn"), size: "xl", hidden: !free.some((l) => l.tracked), cell: (l) => (l.tracked ? (l.batches.length === 0
                    ? t("noBatches")
                    : <Select label={t("batchOf", { item: l.itemName })} value={l.batchId} onChange={(e) => patch(l.key, { batchId: e.target.value })}
                      options={l.batches.map((b) => ({ value: b.id, label: t("batchOption", { batch: b.batchNo, qty: qty(b.qty) }) }))} />) : "") },
                  { key: "remove", header: ti("remove"), kind: "actions", cell: (l) => <Button type="button" variant="ghost" icon="trash" onClick={() => setFree((ls) => ls.filter((x) => x.key !== l.key))}>{ti("remove")}</Button> },
                ]} />
            )}
          </Stack>
        </Card>
      ) : null}
      {kind === "price_credit" ? (
        <Card>
          <Stack>
            <TextInput label={t("amount", { currency: cur })} value={amount} onChange={(e) => { branchOf.settle(); setAmount(e.target.value); }} inputMode="decimal" dir="ltr" error={errors.fields.amount} />
            {taxes.some((x) => x.active) ? (
              <Select label={t("tax")} value={taxId} onChange={(e) => setTaxId(e.target.value)}
                options={[{ value: "", label: t("noTax") }, ...taxes.filter((x) => x.active).map((x) => ({ value: x.id, label: `${x.rate}%${x.inclusive ? ` ${t("inclusive")}` : ""}` }))]} />
            ) : null}
          </Stack>
        </Card>
      ) : null}
      <TextInput label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={1000} />
      <Actions>
        <Button variant="primary" type="submit" disabled={pending}>{kind === "goods" ? t("postGoods") : t("postCredit")}</Button>
        {back ? <Button variant="ghost" href={back}>{c("back")}</Button> : null}
      </Actions>
      <ConfirmDialog open={confirm} tone="danger" title={kind === "goods" ? t("confirmGoodsTitle") : t("confirmCreditTitle")} description={t("noUndo")}
        onClose={() => setConfirm(false)} onConfirm={() => void post()} confirmLabel={t("confirm")} cancelLabel={c("cancel")} pending={pending}>
        <Text>{kind === "goods" ? (sources.length > 1 && source ? t("confirmGoodsFrom", { count: sentCount, warehouse: source.name }) : t("confirmGoods", { count: sentCount })) : t("confirmCredit", { amount: money(typed(amount) || "0", cur) })}</Text>
      </ConfirmDialog>
    </Form>
  );
}

/** ReturnForm that opens empty on the next visit after a successful create (FreshForm, final fix wave 2). */
export function ReturnForm(props: Parameters<typeof ReturnFormBody>[0]) {
  return <FreshForm><ReturnFormBody {...props} /></FreshForm>;
}
