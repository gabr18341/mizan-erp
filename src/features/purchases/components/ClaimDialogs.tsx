"use client";

import { useTranslations } from "next-intl";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { ConfirmDialog, FormDialog } from "@/components/ui/dialogs";
import { CellInput, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { carryBranch } from "@/lib/branch/current-branch";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ClaimableLine, ClaimReason, ClaimRow } from "@/types/claims";
import type { Currency } from "@/types/purchases";
import { cancelClaimAction, cancelSettlementAction, postClaimAction, settleClaimAction } from "../actions";
import { typed } from "../purchase-model";
import { claimErrorsOf } from "./claim-errors";
import { money, qty } from "./format";
import { NO_PURCHASE_ERRORS } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";

const REASONS: ClaimReason[] = ["missing", "damaged"];
type Common = { companyId: string; open: boolean; onClose: () => void; /** it was done: the page is read again */ onDone: () => void };

/**
 * One press of a claim dialog: ONE request id until an answer settles it. A lost answer keeps the id and what was typed, so the next press, in the same dialog or in
 * the dialog opened again, sends the same request and the server gives back what it had recorded. An answer that names what an earlier press recorded is said in the dialog.
 */
function useClaimPress(currency: Currency, shown: readonly string[], items: Record<string, string> = {}) {
  const t = useTranslations("purchases.claims");
  const tc = useTranslations("purchases.claims.errors");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const ids = useDocumentRequestId();
  const busy = useRef(false);
  const [pending, setPending] = useState(false);
  /** the last press has no answer: it may have been recorded, and what was sent stays on the screen */
  const [lost, setLost] = useState(false);
  const [errors, setErrors] = useErrorState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  async function press<T>(send: (requestId: string) => Promise<ActionResult<T>>, done: (res: Extract<ActionResult<T>, { ok: true }>) => void) {
    if (busy.current) return;
    busy.current = true;
    setPending(true);
    setErrors(NO_PURCHASE_ERRORS);
    let stale = false;
    const res = await send(ids.get()).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    busy.current = false;
    setPending(false);
    setLost(!res);
    if (res?.ok) { ids.reset(); done(res); return; }
    if (ids.refused(res)) return;
    setErrors(res ? claimErrorsOf(tc, tp, te, res, { currency, shown, item: (id) => items[id], anyItem: t("theseGoods") }) : { ...NO_PURCHASE_ERRORS, form: stale ? te("staleVersion") : t("lost") });
  }
  return { press, pending, lost, errors, setErrors, earlier: ids.earlier };
}

/** «أغلق الباقي»: the quantity and the reason of each item that will not come, and what the supplier said of it, if he did. */
export function CloseRestDialog({ companyId, invoice, lines: now, open, onClose, onDone }: Common & { invoice: { id: string; currency: Currency }; lines: ClaimableLine[] }) {
  const t = useTranslations("purchases.claims");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const notify = useNotify();
  const { press, pending, lost, errors, setErrors, earlier } = useClaimPress(invoice.currency, ["claim_date", "supplier_ref", "notes"]);
  const blank = (l: ClaimableLine) => ({ ...l, qty: String(l.open), reason: "missing" as ClaimReason });
  const [form, setForm] = useState(() => ({ of: now, rows: now.map(blank), touched: false }));
  const [outcome, setOutcome] = useState<"open" | "accepted" | "rejected">("open");
  const [date, setDate] = useState("");
  const [supplierRef, setSupplierRef] = useState("");
  const [notes, setNotes] = useState("");
  /** the lines of the last press: a refusal names the n-th of them */
  const [sent, setSent] = useState<string[]>([]);
  // read again since: what was typed stays, what is left follows
  if (form.of !== now && !pending && !lost) setForm({ of: now, touched: form.touched, rows: now.map((l) => { const was = form.touched ? form.rows.find((r) => r.lineId === l.lineId) : undefined; return was ? { ...was, open: l.open } : blank(l); }) });
  const patch = (lineId: string, p: { qty?: string; reason?: ClaimReason }) => { setErrors(NO_PURCHASE_ERRORS); setForm((f) => ({ ...f, touched: true, rows: f.rows.map((r) => (r.lineId === lineId ? { ...r, ...p } : r)) })); };
  const picked = form.rows.filter((r) => r.qty.trim() !== "" && typed(r.qty) !== "0");

  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (picked.length === 0) return setErrors({ ...NO_PURCHASE_ERRORS, form: t("errors.lines.invalid") });
    const bad = picked.flatMap((r, i) => (!(Number(typed(r.qty)) > 0) ? [[i + 1, t("errors.qty.invalid")]] : Number(typed(r.qty)) > r.open ? [[i + 1, t("overOpen", { open: qty(r.open) })]] : []));
    setSent(picked.map((r) => r.lineId));
    if (bad.length > 0) return setErrors({ ...NO_PURCHASE_ERRORS, lines: Object.fromEntries(bad) });
    void press((requestId) => postClaimAction({
      companyId, requestId, invoiceId: invoice.id, outcome, ...(date ? { claimDate: date } : {}), ...(notes.trim() ? { notes: notes.trim() } : {}), ...(outcome !== "open" && supplierRef.trim() ? { supplierRef: supplierRef.trim() } : {}),
      lines: picked.map((r) => ({ invoiceLineId: r.lineId, unitId: r.unitId, qty: typed(r.qty), reason: r.reason })),
    }), (res) => {
      const d = res.data as { id: string; number: string };
      const doc = { id: d.id, label: d.number, href: carryBranch(`/${companyId}/purchases/claims/${d.id}`, window.location.search) };
      onClose();
      notify.success(t(`posted.${outcome}`, { number: d.number }), { doc, testId: "claim-saved" });
      const order = res.warnings.find((w) => w.code === "ORDER_STILL_OPEN")?.detail as { detail?: { order_id?: string; number?: string } } | undefined;
      if (order?.detail?.order_id) notify.warning(t("orderStillOpen", { number: order.detail.number ?? "" }), doc, { op: "order", action: <Button href={carryBranch(`/${companyId}/purchases/orders/${order.detail.order_id}`, window.location.search)}>{t("openOrder")}</Button> });
      setForm((f) => ({ ...f, touched: false }));
      setOutcome("open"); setDate(""); setSupplierRef(""); setNotes("");
      onDone();
    });
  }
  return (
    <FormDialog open={open} wide title={t("closeTitle")} description={t("closeIntro")} onClose={onClose} onSubmit={submit} pending={pending} stall={{ message: ui.stalled }}
      error={errors.form} refusal={errors.refusal} submitLabel={t("closeSubmit")} cancelLabel={c("cancel")}>
      <RecordedBefore answer={earlier} list={`/${companyId}/purchases/claims?tab=all`} open={(id) => `/${companyId}/purchases/claims/${id}`} />
      <DataTable label={t("lines")} rows={form.rows} rowKey={(r) => r.lineId} editable gridFrom="md" errorSummary={ui.tableErrors} rowError={(r) => errors.lines[sent.indexOf(r.lineId) + 1]}
        rowAttrs={(r) => ({ "data-testid": `claim-line-${r.lineId}` })} columns={[
          { key: "item", header: t("item"), kind: "name", cell: (r) => <bdi>{r.itemName}</bdi> },
          { key: "open", header: t("left"), kind: "num", cell: (r) => <bdi dir="ltr">{`${qty(r.open)} ${r.unitName}`}</bdi> },
          { key: "qty", header: t("qty"), kind: "num", size: "s", cell: (r) => <CellInput label={t("qtyOf", { item: r.itemName })} value={r.qty} inputMode="decimal" dir="ltr" onChange={(e) => patch(r.lineId, { qty: e.target.value })} /> },
          { key: "reason", header: t("reason"), size: "m", cell: (r) => <Select label={t("reasonOf", { item: r.itemName })} value={r.reason} onChange={(e) => patch(r.lineId, { reason: e.target.value as ClaimReason })}
            options={REASONS.map((x) => ({ value: x, label: t(`reasonName.${x}`) }))} /> },
        ]} />
      <Text variant="meta">{t("zeroStays")}</Text>
      <RadioGroup legend={t("supplierSaid")} name="claim-outcome" value={outcome} onChange={(v) => setOutcome(v as typeof outcome)}
        options={(["open", "accepted", "rejected"] as const).map((x) => ({ value: x, label: t(`said.${x}`) }))} />
      <Text variant="meta">{t(`saidHint.${outcome}`)}</Text>
      {outcome !== "open" ? <TextInput label={t("supplierRef")} value={supplierRef} onChange={(e) => setSupplierRef(e.target.value)} maxLength={60} dir="ltr" error={errors.fields.supplier_ref} /> : null}
      <DateInput label={t("date")} value={date} onChange={setDate} messages={ui.date} hint={t("dateHint")} error={errors.fields.claim_date} />
      <TextInput label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={400} error={errors.fields.notes} />
    </FormDialog>
  );
}

/** «سجّل رد المورد»: he accepts all of what is open or a part (a credit note is made), or refuses it (a loss). */
export function SettleDialog({ companyId, claim, items, open, onClose, onDone }: Common & { claim: ClaimRow; items?: Record<string, string> }) {
  const t = useTranslations("purchases.claims");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const notify = useNotify();
  const { press, pending, errors, setErrors, earlier } = useClaimPress(claim.currency, ["amount", "settle_date", "supplier_ref"], items);
  const [outcome, setOutcome] = useState<"accepted" | "rejected">("accepted");
  /** null = all that is open, whatever that is by now */
  const [amount, setAmount] = useState<string | null>(null);
  const [date, setDate] = useState("");
  const [supplierRef, setSupplierRef] = useState("");
  const shown = amount ?? claim.open.toFixed(2);

  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!(Number(typed(shown)) > 0)) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { amount: t("errors.amount.invalid") } });
    setAmount(shown); // what is sent stays, whatever is read again
    void press((requestId) => settleClaimAction({ companyId, requestId, claimId: claim.id, outcome, amount: typed(shown), ...(date ? { settleDate: date } : {}), ...(supplierRef.trim() ? { supplierRef: supplierRef.trim() } : {}) }), () => {
      onClose();
      notify.success(t(`settled.${outcome}`, { number: claim.number }), { doc: { id: claim.id, label: claim.number, href: carryBranch(`/${companyId}/purchases/claims/${claim.id}`, window.location.search) }, testId: "claim-settled" });
      setOutcome("accepted"); setAmount(null); setDate(""); setSupplierRef("");
      onDone();
    });
  }
  return (
    <FormDialog open={open} title={t("settleTitle", { number: claim.number })} onClose={onClose} onSubmit={submit} pending={pending} stall={{ message: ui.stalled }}
      error={errors.form} refusal={errors.refusal} submitLabel={t("settleSubmit")} cancelLabel={c("cancel")}>
      <RecordedBefore answer={earlier} list={`/${companyId}/purchases/claims/${claim.id}`} />
      <RadioGroup legend={t("supplierSaid")} name={`settle-${claim.id}`} value={outcome} onChange={(v) => { setErrors(NO_PURCHASE_ERRORS); setOutcome(v as typeof outcome); }}
        options={(["accepted", "rejected"] as const).map((x) => ({ value: x, label: t(`said.${x}`) }))} />
      <Text variant="meta">{t(`saidHint.${outcome}`)}</Text>
      <TextInput label={t(claim.openTax > 0 ? "amountBeforeTax" : "amountOf", { currency: claim.currency })} value={shown} onChange={(e) => { setErrors(NO_PURCHASE_ERRORS); setAmount(e.target.value); }} inputMode="decimal" dir="ltr"
        hint={claim.openTax > 0 ? t("openHintTax", { open: money(claim.open, claim.currency), tax: money(claim.openTax, claim.currency) }) : t("openHint", { open: money(claim.open, claim.currency) })} error={errors.fields.amount} />
      <TextInput label={t("supplierRef")} value={supplierRef} onChange={(e) => setSupplierRef(e.target.value)} maxLength={60} dir="ltr" error={errors.fields.supplier_ref} />
      <DateInput label={t("date")} value={date} onChange={setDate} messages={ui.date} hint={t("dateHint")} error={errors.fields.settle_date} />
    </FormDialog>
  );
}

/** «ألغِ المطالبة» or «ألغِ التسوية» (the last one), with a reason. */
export function UndoDialog({ companyId, claim, items, what, open, onClose, onDone }: Common & { claim: ClaimRow; items?: Record<string, string>; what: "claim" | "answer" }) {
  const t = useTranslations("purchases.claims");
  const ui = useUiMessages();
  const notify = useNotify();
  const { press, pending, errors, earlier } = useClaimPress(claim.currency, [], items);
  const [reason, setReason] = useState("");
  const last = claim.lastSettlement;
  function run() {
    void press<unknown>((requestId) => (what === "claim" ? cancelClaimAction({ companyId, claimId: claim.id, reason: reason.trim(), requestId })
      : cancelSettlementAction({ companyId, settlementId: last?.id ?? "", reason: reason.trim(), requestId })), () => {
      onClose();
      notify.success(t(what === "claim" ? "cancelledNow" : "undone", { number: claim.number }), { doc: ofThisPage(claim.id, claim.number), testId: "claim-undone" });
      setReason("");
      onDone();
    });
  }
  return (
    <ConfirmDialog open={open} tone="danger" title={t(what === "claim" ? "cancelTitle" : "undoTitle", { number: claim.number })} onClose={onClose} onConfirm={run} pending={pending} stall={{ message: ui.stalled }}
      confirmLabel={t(what === "claim" ? "cancel" : "undoSettlement")} cancelLabel={t("back")} reason={{ label: t("why"), value: reason, onChange: setReason, required: true, maxLength: 400 }}
      notices={<ErrorAlert error={errors.form} refusal={errors.refusal} />}>
      <RecordedBefore answer={earlier} list={`/${companyId}/purchases/claims/${claim.id}`} />
      <Text>{what === "claim" ? t("cancelBody") : t(`undoBody.${last?.outcome ?? "accepted"}`, { amount: money(last?.amount ?? 0, claim.currency) })}</Text>
    </ConfirmDialog>
  );
}
