"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { ConfirmDialog, FormDialog } from "@/components/ui/dialogs";
import { CellInput, Checkbox, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import { carryBranch } from "@/lib/branch/current-branch";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ClaimableLine, ClaimFigures, ClaimImport, ClaimReason, ClaimRow } from "@/types/claims";
import type { Currency } from "@/types/purchases";
import { cancelClaimAction, cancelSettlementAction, postClaimAction, settleClaimAction } from "../actions";
import { typed } from "../purchase-model";
import type { ClaimRequests } from "./ClaimButtons";
import { claimErrorsOf } from "./claim-errors";
import { claimAsks } from "./claim-freight";
import { money, qty } from "./format";
import { NO_PURCHASE_ERRORS } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";

const REASONS: ClaimReason[] = ["missing", "damaged"];
type Common = { companyId: string; requests: ClaimRequests; open: boolean; onClose: () => void; /** it was done: the page is read again */ onDone: () => void };

/** What a dialog says of its last press; the requests themselves are the page's (ClaimButtons.tsx). */
function useClaimPress({ send, pending, lost, earlier }: ClaimRequests, of: { currency: Currency; taxed?: boolean }, shown: readonly string[], items: Record<string, string> = {}) {
  const t = useTranslations("purchases.claims");
  const tc = useTranslations("purchases.claims.errors");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const [errors, setErrors] = useErrorState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  async function press<B extends { companyId: string; requestId: string }, T>(make: (requestId: string) => B, view: object, call: (body: B) => Promise<ActionResult<T>>, done: (res: Extract<ActionResult<T>, { ok: true }>) => void) {
    setErrors(NO_PURCHASE_ERRORS);
    const was = await send(make, view, call);
    if (!was || was.said) return;
    const { res, stale } = was;
    if (res?.ok) return done(res);
    if (stale) return setErrors({ ...NO_PURCHASE_ERRORS, form: te("staleVersion") });
    if (!res || res.code === "UNKNOWN") return setErrors({ ...NO_PURCHASE_ERRORS, form: t("lost") });
    setErrors(claimErrorsOf(tc, tp, te, res, { ...of, shown, item: (id) => items[id], anyItem: t("theseGoods") }));
  }
  /** refused since by an answer that does not deny it (the session is over): that it may have been recorded is still said */
  const still = lost && errors.form !== t("lost") ? <Alert tone="warning">{t("lost")}</Alert> : null;
  return { press, pending, lost, errors, setErrors, earlier, still };
}

// What each dialog showed when its request went: a page reloaded shows it again. While that request is not judged the fields stand still, for it goes again as it was.
type Row = Omit<ClaimableLine, keyof ClaimFigures> & { qty: string; reason: ClaimReason };
type CloseView = { rows: Row[]; outcome: "open" | "accepted" | "rejected"; date: string; supplierRef: string; notes: string; /** absent: kept by a build that did not ask */ withExpenses?: boolean };
type SettleView = { outcome: "accepted" | "rejected"; amount: string; date: string; supplierRef: string };
type UndoView = { reason: string; last: ClaimRow["lastSettlement"] };

/** «أغلق الباقي»: the quantity and the reason of each item that will not come, and what the supplier said of it, if he did. */
export function CloseRestDialog({ companyId, requests, invoice, lines: now, open, onClose, onDone }: Common & { invoice: { id: string; currency: Currency; importOf?: ClaimImport }; lines: ClaimableLine[] }) {
  const t = useTranslations("purchases.claims");
  const ui = useUiMessages();
  const notify = useNotify();
  const { press, pending, lost, errors, setErrors, earlier, still } = useClaimPress(requests, invoice, ["claim_date", "supplier_ref", "notes"]);
  const was = requests.kept?.view as CloseView | undefined;
  const blank = ({ lineId, itemName, unitId, unitName, open: left }: ClaimableLine): Row => ({ lineId, itemName, unitId, unitName, open: left, qty: String(left), reason: "missing" as ClaimReason });
  const [form, setForm] = useState(() => ({ of: now, rows: was?.rows ?? now.map(blank), touched: !!was }));
  const [outcome, setOutcome] = useState<CloseView["outcome"]>(was?.outcome ?? "open");
  const [date, setDate] = useState(was?.date ?? "");
  const [supplierRef, setSupplierRef] = useState(was?.supplierRef ?? "");
  const [notes, setNotes] = useState(was?.notes ?? "");
  /** the box of the freight and expenses; null = not touched: as the terms say */
  const [asked, setAsked] = useState<boolean | null>(was ? !!was.withExpenses : null);
  const imported = invoice.importOf, withExpenses = lost ? !!asked : !!imported && (asked ?? imported.cif);
  /** the lines of the last press: a refusal names the n-th of them */
  const [sent, setSent] = useState<string[]>([]);
  // read again since: what was typed stays, what is left follows
  if (form.of !== now && !pending && !lost) setForm({ of: now, touched: form.touched, rows: now.map((l) => { const r = form.touched ? form.rows.find((x) => x.lineId === l.lineId) : undefined; return r ? { ...r, open: l.open } : blank(l); }) });
  const patch = (lineId: string, p: { qty?: string; reason?: ClaimReason }) => { setErrors(NO_PURCHASE_ERRORS); setForm((f) => ({ ...f, touched: true, rows: f.rows.map((r) => (r.lineId === lineId ? { ...r, ...p } : r)) })); };
  // always of the lines as the page read them last: a row that was touched keeps what it was before he went to distribute
  const asks = imported && !lost ? claimAsks(now, Object.fromEntries(form.rows.map((r) => [r.lineId, typed(r.qty)])), imported) : null;
  const picked = form.rows.filter((r) => r.qty.trim() !== "" && typed(r.qty) !== "0");

  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (picked.length === 0) return setErrors({ ...NO_PURCHASE_ERRORS, form: t("errors.lines.invalid") });
    const bad = picked.flatMap((r, i) => (!(Number(typed(r.qty)) > 0) ? [[i + 1, t("errors.qty.invalid")]] : Number(typed(r.qty)) > r.open ? [[i + 1, t("overOpen", { open: qty(r.open) })]] : []));
    setSent(picked.map((r) => r.lineId));
    if (!lost) setAsked(imported ? withExpenses : null); // what is sent stays as it is shown, whatever is read again
    if (bad.length > 0 && !lost) return setErrors({ ...NO_PURCHASE_ERRORS, lines: Object.fromEntries(bad) });
    return press((requestId) => ({
      companyId, requestId, invoiceId: invoice.id, outcome, ...(date ? { claimDate: date } : {}), ...(notes.trim() ? { notes: notes.trim() } : {}), ...(outcome !== "open" && supplierRef.trim() ? { supplierRef: supplierRef.trim() } : {}), ...(withExpenses ? { includesExpenses: true as const } : {}),
      lines: picked.map((r) => ({ invoiceLineId: r.lineId, unitId: r.unitId, qty: typed(r.qty), reason: r.reason })),
    }), { rows: form.rows, outcome, date, supplierRef, notes, withExpenses } satisfies CloseView, postClaimAction, (res) => {
      const d = res.data as { id: string; number: string; status?: string; amount?: number; freight_amount?: number };
      const doc = { id: d.id, label: d.number, href: carryBranch(`/${companyId}/purchases/claims/${d.id}`, window.location.search) };
      onClose();
      if (d.status === "cancelled") notify.warning(t("cancelledSince", { number: d.number }), doc, { op: "again" });
      else notify.success(Number(d.freight_amount ?? 0) > 0 ? t(`postedWith.${outcome}`, { number: d.number, amount: money(d.amount ?? 0, invoice.currency), freight: money(d.freight_amount ?? 0, invoice.currency) }) : t(`posted.${outcome}`, { number: d.number }), { doc, testId: "claim-saved" });
      const order = res.warnings.find((w) => w.code === "ORDER_STILL_OPEN")?.detail as { detail?: { order_id?: string; number?: string } } | undefined;
      if (order?.detail?.order_id) notify.warning(t("orderStillOpen", { number: order.detail.number ?? "" }), doc, { op: "order", action: <Button href={carryBranch(`/${companyId}/purchases/orders/${order.detail.order_id}`, window.location.search)}>{t("openOrder")}</Button> });
      setForm((f) => ({ ...f, touched: false }));
      setOutcome("open"); setDate(""); setSupplierRef(""); setNotes(""); setAsked(null);
      onDone();
    });
  }
  return (
    <FormDialog open={open} wide title={t("closeTitle")} description={t("closeIntro")} onClose={onClose} onSubmit={submit} pending={pending} stall={{ message: ui.stalled }}
      error={errors.form} refusal={errors.refusal} submitLabel={t("closeSubmit")} cancelLabel={t("back")}>
      {still}
      <RecordedBefore answer={earlier} list={`/${companyId}/purchases/claims?tab=all`} open={(id) => `/${companyId}/purchases/claims/${id}`} />
      <DataTable label={t("lines")} rows={form.rows} rowKey={(r) => r.lineId} editable gridFrom="md" errorSummary={ui.tableErrors} rowError={(r) => errors.lines[sent.indexOf(r.lineId) + 1]}
        rowAttrs={(r) => ({ "data-testid": `claim-line-${r.lineId}` })} columns={[
          { key: "item", header: t("item"), kind: "name", cell: (r) => <bdi>{r.itemName}</bdi> },
          { key: "open", header: t("left"), kind: "num", cell: (r) => <bdi dir="ltr">{`${qty(r.open)} ${r.unitName}`}</bdi> },
          { key: "qty", header: t("qty"), kind: "num", size: "s", cell: (r) => <CellInput label={t("qtyOf", { item: r.itemName })} value={r.qty} disabled={lost} inputMode="decimal" dir="ltr" onChange={(e) => patch(r.lineId, { qty: e.target.value })} /> },
          { key: "reason", header: t("reason"), size: "m", cell: (r) => <Select label={t("reasonOf", { item: r.itemName })} value={r.reason} disabled={lost} onChange={(e) => patch(r.lineId, { reason: e.target.value as ClaimReason })}
            options={REASONS.map((x) => ({ value: x, label: t(`reasonName.${x}`) }))} /> },
        ]} />
      <Text variant="meta">{t("zeroStays")}</Text>
      {imported || (lost && withExpenses) ? (
        <Stack>
          <Checkbox label={t("withExpenses")} checked={withExpenses} disabled={lost} onChange={(e) => { setErrors(NO_PURCHASE_ERRORS); setAsked(e.target.checked); }} />
          {!asks ? null : <>
            {imported?.cif ? <Text variant="meta">{t("withCif")}</Text> : null}
            {!withExpenses ? <Text variant="meta">{t(asks.spreads ? "withOff" : "withOffLoss")}</Text> : asks.carries ? <Text variant="meta">{t("withOn", { amount: money(asks.freight, invoice.currency), total: money(asks.total, invoice.currency) })}</Text> : <Alert tone="warning">{t("withNone")}</Alert>}
          </>}
          {asks && withExpenses && outcome === "rejected" ? <Alert tone="warning">{t(asks.spreads ? "withRefused" : "withRefusedLoss")}</Alert> : null}
        </Stack>
      ) : null}
      <RadioGroup legend={t("supplierSaid")} name="claim-outcome" value={outcome} disabled={lost} onChange={(v) => setOutcome(v as typeof outcome)}
        options={(["open", "accepted", "rejected"] as const).map((x) => ({ value: x, label: t(`said.${x}`) }))} />
      <Text variant="meta">{t(`saidHint.${outcome}`)}</Text>
      {outcome !== "open" ? <TextInput label={t("supplierRef")} value={supplierRef} onChange={(e) => setSupplierRef(e.target.value)} maxLength={60} dir="ltr" disabled={lost} error={errors.fields.supplier_ref} /> : null}
      <DateInput label={t("date")} value={date} onChange={setDate} messages={ui.date} disabled={lost} hint={t("dateHint")} error={errors.fields.claim_date} />
      <TextInput label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={400} disabled={lost} error={errors.fields.notes} />
    </FormDialog>
  );
}

/** «سجّل رد المورد»: he accepts all of what is open or a part (a credit note is made), or refuses it (a loss). */
export function SettleDialog({ companyId, requests, claim, items, open, onClose, onDone }: Common & { claim: ClaimRow; items?: Record<string, string> }) {
  const t = useTranslations("purchases.claims");
  const ui = useUiMessages();
  const notify = useNotify();
  const { press, pending, lost, errors, setErrors, earlier, still } = useClaimPress(requests, { currency: claim.currency, taxed: claim.tax > 0 }, ["amount", "settle_date", "supplier_ref"], items);
  const was = requests.kept?.view as SettleView | undefined;
  const [outcome, setOutcome] = useState<SettleView["outcome"]>(was?.outcome ?? "accepted");
  /** null = all that is open, whatever that is by now */
  const [amount, setAmount] = useState<string | null>(was?.amount ?? null);
  const [date, setDate] = useState(was?.date ?? "");
  const [supplierRef, setSupplierRef] = useState(was?.supplierRef ?? "");
  const shown = amount ?? claim.open.toFixed(2);

  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!(Number(typed(shown)) > 0)) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { amount: t("errors.amount.invalid") } });
    setAmount(shown); // what is sent stays, whatever is read again
    return press((requestId) => ({ companyId, requestId, claimId: claim.id, outcome, amount: typed(shown), ...(date ? { settleDate: date } : {}), ...(supplierRef.trim() ? { supplierRef: supplierRef.trim() } : {}) }), { outcome, amount: shown, date, supplierRef } satisfies SettleView, settleClaimAction, (res) => {
      onClose();
      const doc = { id: claim.id, label: claim.number, href: carryBranch(`/${companyId}/purchases/claims/${claim.id}`, window.location.search) };
      if ((res.data as { settlement?: { status?: string } } | null)?.settlement?.status === "cancelled") notify.warning(t("cancelledSince", { number: claim.number }), doc, { op: "again" });
      else notify.success(t(`settled.${outcome}`, { number: claim.number }), { doc, testId: "claim-settled" });
      setOutcome("accepted"); setAmount(null); setDate(""); setSupplierRef("");
      onDone();
    });
  }
  return (
    <FormDialog open={open} title={t("settleTitle", { number: claim.number })} onClose={onClose} onSubmit={submit} pending={pending} stall={{ message: ui.stalled }}
      error={errors.form} refusal={errors.refusal} submitLabel={t("settleSubmit")} cancelLabel={t("back")}>
      {still}
      <RecordedBefore answer={earlier} list={`/${companyId}/purchases/claims/${claim.id}`} />
      <RadioGroup legend={t("supplierSaid")} name={`settle-${claim.id}`} value={outcome} disabled={lost} onChange={(v) => { setErrors(NO_PURCHASE_ERRORS); setOutcome(v as typeof outcome); }}
        options={(["accepted", "rejected"] as const).map((x) => ({ value: x, label: t(`said.${x}`) }))} />
      <Text variant="meta">{t(`saidHint.${outcome}`)}</Text>
      <TextInput label={t(claim.tax > 0 ? "amountBeforeTax" : "amountOf", { currency: claim.currency })} value={shown} onChange={(e) => { setErrors(NO_PURCHASE_ERRORS); setAmount(e.target.value); }} disabled={lost} inputMode="decimal" dir="ltr"
        hint={lost ? undefined : claim.tax > 0 ? t("openHintTax", { open: money(claim.open, claim.currency), tax: money(claim.openTax, claim.currency) }) : t("openHint", { open: money(claim.open, claim.currency) })} error={errors.fields.amount} />
      {claim.openFreight > 0 && !lost ? <Text variant="meta">{t("openFreight", { freight: money(claim.openFreight, claim.currency) })}</Text> : null}
      {claim.openFreight > 0 && outcome === "rejected" ? <Alert tone="warning">{t("openFreightRefused")}</Alert> : null}
      <TextInput label={t("supplierRef")} value={supplierRef} onChange={(e) => setSupplierRef(e.target.value)} maxLength={60} dir="ltr" disabled={lost} error={errors.fields.supplier_ref} />
      <DateInput label={t("date")} value={date} onChange={setDate} messages={ui.date} disabled={lost} hint={t("dateHint")} error={errors.fields.settle_date} />
    </FormDialog>
  );
}

/** What the cancel of an answer takes back. Of an acceptance the credit note's own total, tax and all, as its paper says it; a refusal lost the amount without its tax. */
export function undoWords(t: (key: string, values: Record<string, string>) => string, last: ClaimRow["lastSettlement"], currency: Currency): string {
  if (last?.outcome === "rejected") return t("undoBody.rejected", { amount: money(last.amount, currency) });
  const total = money(unitsToFixed(cents(last?.amount ?? 0) + cents(last?.tax ?? 0), 2), currency);
  return last && last.tax > 0 ? t("undoBody.acceptedTax", { amount: total, tax: money(last.tax, currency) }) : t("undoBody.accepted", { amount: total });
}
const cents = (v: number) => parseUnits(String(v), 2) ?? BigInt(0);

/** «ألغِ المطالبة» or «ألغِ التسوية» (the last one), with a reason. */
export function UndoDialog({ companyId, requests, claim, items, what, open, onClose, onDone }: Common & { claim: ClaimRow; items?: Record<string, string>; what: "claim" | "answer" }) {
  const t = useTranslations("purchases.claims");
  const ui = useUiMessages();
  const notify = useNotify();
  const { press, pending, lost, errors, earlier, still } = useClaimPress(requests, claim, [], items);
  const was = requests.kept?.view as UndoView | undefined;
  const [reason, setReason] = useState(was?.reason ?? "");
  const last = was ? was.last : claim.lastSettlement;
  function run() {
    const said = reason.trim();
    return press((requestId) => ({ companyId, claimId: claim.id, settlementId: last?.id ?? "", reason: said, requestId }), { reason, last } satisfies UndoView,
      ({ claimId, settlementId, ...b }): Promise<ActionResult<unknown>> => (what === "claim" ? cancelClaimAction({ ...b, claimId }) : cancelSettlementAction({ ...b, settlementId })), () => {
      onClose();
      notify.success(t(what === "claim" ? "cancelledNow" : "undone", { number: claim.number }), { doc: ofThisPage(claim.id, claim.number), testId: "claim-undone" });
      setReason("");
      onDone();
    });
  }
  return (
    <ConfirmDialog open={open} tone="danger" title={t(what === "claim" ? "cancelTitle" : "undoTitle", { number: claim.number })} onClose={onClose} onConfirm={run} pending={pending} stall={{ message: ui.stalled }}
      confirmLabel={t(what === "claim" ? "cancel" : "undoSettlement")} cancelLabel={t("back")} reason={{ label: t("why"), value: reason, onChange: (v) => { if (!lost) setReason(v); }, required: true, maxLength: 400 }}
      notices={<ErrorAlert error={errors.form} refusal={errors.refusal} />}>
      {still}
      <RecordedBefore answer={earlier} list={`/${companyId}/purchases/claims/${claim.id}`} />
      <Text>{what === "claim" ? t("cancelBody") : undoWords(t, last, claim.currency)}</Text>
    </ConfirmDialog>
  );
}
