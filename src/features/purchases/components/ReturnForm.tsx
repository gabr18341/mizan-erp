"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { CellInput, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { isRequestConflict, useRequestId } from "@/lib/hooks/useRequestId";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { PurchaseInvoiceDetail, SupplierRow } from "@/types/purchases";
import type { SaleTax } from "@/types/sales";
import { postPurchaseReturnAction } from "../actions";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf, recordFix } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";
import { money, qty } from "./format";

type Kind = "goods" | "price_credit";

/** What a line may still give back, in its own unit: received - returned before (6 decimals, never below zero). */
export function returnable(l: { qty: number; factor: number; id: string }, returnedBase: Record<string, number>): number {
  const back = (returnedBase[l.id] ?? 0) / (l.factor || 1);
  return Math.max(0, Number((l.qty - back).toFixed(6)));
}

/**
 * A purchase return or a supplier credit note (PRD 05 §3, §8). Goods go back from an invoice's lines (the original price, batch and tax;
 * at most what is still returnable per line). A credit note is an amount without goods (a price reduction), on an invoice or on the
 * supplier's account. Neither can be undone (no reversal exists, owner decision): the confirmation says so before anything is posted.
 * A return of a batch the sales already took part of is refused with the batch's figures and the item's page (Review Focus 3).
 */
export function ReturnForm({ companyId, invoice, kind: initialKind, suppliers, branches, taxes, back }: {
  companyId: string; invoice: PurchaseInvoiceDetail | null; kind: Kind; suppliers: SupplierRow[]; branches: { id: string; name: string }[]; taxes: SaleTax[];
  back?: string | null;
}) {
  const t = useTranslations("purchases.returns");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const router = useRouter();
  const ids = useRequestId();
  const busy = useRef(false);
  const [kind, setKind] = useState<Kind>(invoice ? initialKind : "price_credit");
  const [qtys, setQtys] = useState<Record<string, string>>({});
  const [amount, setAmount] = useState("");
  const [taxId, setTaxId] = useState("");
  const [supplierId, setSupplierId] = useState(invoice?.supplierId ?? "");
  const [branchId, setBranchId] = useState(branches[0]?.id ?? "");
  const [supplierRef, setSupplierRef] = useState("");
  const [notes, setNotes] = useState("");
  const [confirm, setConfirm] = useState(false);
  const [pending, setPending] = useState(false);
  const [errors, setErrors] = useState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const cur = invoice?.currency ?? suppliers.find((s) => s.id === supplierId)?.currency ?? "SDG";
  const picked = (invoice?.lines ?? []).filter((l) => Number(qtys[l.id] ?? "") > 0);

  function body() {
    if (kind === "goods") {
      return { kind, invoiceId: invoice?.id, lines: picked.map((l) => ({ originalLineId: l.id, qty: qtys[l.id].trim() })),
        ...(supplierRef.trim() ? { supplierRef: supplierRef.trim() } : {}), ...(notes.trim() ? { notes: notes.trim() } : {}) };
    }
    return { kind, ...(invoice ? { invoiceId: invoice.id } : { supplierId, branchId }), amount: amount.trim(), ...(taxId ? { taxId } : {}),
      ...(supplierRef.trim() ? { supplierRef: supplierRef.trim() } : {}), ...(notes.trim() ? { notes: notes.trim() } : {}) };
  }

  function ask(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setErrors(NO_PURCHASE_ERRORS);
    if (kind === "goods" && picked.length === 0) return setErrors({ ...NO_PURCHASE_ERRORS, form: t("pickSome") });
    const over = (invoice?.lines ?? []).map((l, i) => [i + 1, Number(qtys[l.id] ?? 0) > returnable(l, invoice?.returnedBase ?? {})] as const).filter(([, bad]) => bad);
    if (kind === "goods" && over.length) return setErrors({ ...NO_PURCHASE_ERRORS, lines: Object.fromEntries(over.map(([n]) => [n, t("overReturnable")])) });
    if (kind === "price_credit" && !(Number(amount) > 0)) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { amount: t("amountRequired") } });
    if (kind === "price_credit" && !invoice && !supplierId) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { supplier_id: t("supplierRequired") } });
    setConfirm(true);
  }

  async function post() {
    if (busy.current) return;
    const b = body();
    busy.current = true;
    setPending(true);
    let stale = false;
    const res = await postPurchaseReturnAction({ companyId, ...b, requestId: ids.forAttempt(JSON.stringify(b)) }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setConfirm(false);
    if (res?.ok) {
      ids.reset();
      router.push(`/${companyId}/purchases/returns/${String((res.data as { id?: string } | null)?.id ?? "")}?saved=1`);
      return;
    }
    setPending(false);
    if (isRequestConflict(res)) ids.reset();
    // a line's error: the n-th line SENT, shown on its row of the invoice
    const mapped = res ? purchaseErrorsOf(tp, te, res, { currency: cur, shown: ["amount", "supplier_id", "branch_id", "return_date"],
      itemName: (id) => invoice?.lines.find((l) => l.itemId === id)?.itemName }) : { ...NO_PURCHASE_ERRORS, form: te(stale ? "staleVersion" : "network") };
    const lines: Record<number, string> = {};
    for (const [n, text] of Object.entries(mapped.lines)) {
      const sent = picked[Number(n) - 1];
      const row = sent ? (invoice?.lines.indexOf(sent) ?? -1) + 1 : 0;
      if (row > 0) lines[row] = text;
    }
    setErrors({ ...mapped, lines });
  }

  const fix = recordFix(errors.refusal, { supplierId });
  return (
    <Form onSubmit={ask} gap="lg">
      {errors.form ? <Alert tone="error" action={<FixLink fix={fix} refusal={fix ? null : errors.refusal} />}><span data-testid="purchase-error">{errors.form}</span></Alert> : null}
      <Card>
        <Stack>
          {invoice ? (
            <RadioGroup legend={t("kindLegend")} name="return-kind" value={kind} onChange={(v) => { setErrors(NO_PURCHASE_ERRORS); setKind(v as Kind); }}
              options={[{ value: "goods", label: t("kindName.goods") }, { value: "price_credit", label: t("kindName.price_credit") }]} />
          ) : <Text variant="meta">{t("withoutInvoice")}</Text>}
          <Text variant="meta">{kind === "goods" ? t("goodsIntro") : t("creditIntro")}</Text>
          {!invoice ? (
            <>
              <SearchSelect label={t("supplier")} options={suppliers.map((s) => ({ value: s.id, label: s.name, hint: s.code }))} messages={ui.select} value={supplierId}
                onChange={setSupplierId} error={errors.fields.supplier_id} />
              {branches.length > 1 ? <Select label={t("branch")} value={branchId} onChange={(e) => setBranchId(e.target.value)} options={branches.map((b) => ({ value: b.id, label: b.name }))} error={errors.fields.branch_id} /> : null}
            </>
          ) : null}
          <TextInput label={t("supplierRef")} value={supplierRef} onChange={(e) => setSupplierRef(e.target.value)} maxLength={60} dir="ltr" hint={t("supplierRefHint")} />
        </Stack>
      </Card>
      {kind === "goods" && invoice ? (
        <Card>
          <Stack>
            <Heading>{t("lines")}</Heading>
            <DataTable label={t("lines")} rows={invoice.lines} rowKey={(l) => l.id} editable gridFrom="md" rowError={(l) => errors.lines[invoice.lines.indexOf(l) + 1]}
              errorSummary={ui.tableErrors} rowAttrs={(l) => ({ "data-testid": `rline-${l.itemCode}` })} columns={[
                { key: "item", header: t("item"), kind: "name", cell: (l) => <><bdi>{l.itemName}</bdi>{l.batchNo ? <Text variant="meta">{t("batch", { batch: l.batchNo })}</Text> : null}</> },
                { key: "received", header: t("received"), kind: "num", cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
                { key: "left", header: t("returnable"), kind: "num", cell: (l) => <bdi dir="ltr">{qty(returnable(l, invoice.returnedBase))}</bdi> },
                { key: "price", header: t("price"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.unitCost, cur)}</bdi> },
                { key: "qty", header: t("qty"), kind: "num", size: "s", cell: (l) => (returnable(l, invoice.returnedBase) > 0
                  ? <CellInput label={t("qtyOf", { item: l.itemName })} value={qtys[l.id] ?? ""} inputMode="decimal" dir="ltr" placeholder="0"
                    onChange={(e) => { setErrors(NO_PURCHASE_ERRORS); setQtys((q) => ({ ...q, [l.id]: e.target.value })); }} />
                  : t("nothingLeft")) },
              ]} />
          </Stack>
        </Card>
      ) : null}
      {kind === "price_credit" ? (
        <Card>
          <Stack>
            <TextInput label={t("amount", { currency: cur })} value={amount} onChange={(e) => setAmount(e.target.value)} inputMode="decimal" dir="ltr" error={errors.fields.amount} />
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
        <Text>{kind === "goods" ? t("confirmGoods", { count: picked.length }) : t("confirmCredit", { amount: money(amount || "0", cur) })}</Text>
      </ConfirmDialog>
    </Form>
  );
}
