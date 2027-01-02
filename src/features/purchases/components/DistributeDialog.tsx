"use client";

import { useLocale, useTranslations } from "next-intl";
import { Fragment, useCallback, useEffect, useState } from "react";
import type { FormEvent } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { ConfirmDialog, FormDialog } from "@/components/ui/dialogs";
import { CellInput, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Row as Line } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { Link } from "@/components/ui/Link";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { cancelVoucherAction } from "@/features/accounting/actions";
import type { ActionResult } from "@/lib/actions/result";
import { carryBranch } from "@/lib/branch/current-branch";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { byName, ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";
import { kept, shareOut } from "@/lib/purchases/distribute";
import type { DistributionRow, OpenExpense, ShareLine, SourceBasis, UnallocatedReport } from "@/types/distributions";
import type { ExpenseDoc } from "@/types/import-expense";
import { cancelDistributionAction, cancelImportExpenseAction, distributionFormAction, expenseDocsAction, findExpensesAction, postDistributionAction } from "../actions";
import { typed } from "../purchase-model";
import type { DistributionPlace } from "./DistributeButtons";
import { distributionErrorsOf, NO_DISTRIBUTION_ERRORS } from "./distribution-errors";
import type { DistributionErrors } from "./distribution-errors";
import { day, money, qty } from "./format";
import { docOf } from "./new-expense";
import type { ClaimRequests } from "./KeptRequests";
import type { Recorded } from "./NewExpense";

const NewExpense = lazyRetry(() => import("./NewExpense").then((m) => m.NewExpensePanel));

type Common = { at: DistributionPlace; requests: ClaimRequests; open: boolean; onClose: () => void; /** the next window starts empty */ onAfresh: () => void; /** it was done: the page is read again */ onDone: () => void };
/** An expense that may be chosen: `left` is what this window may take of it (in an edit its own part is given back). */
type Pick = Pick0 & { left: number; basis: SourceBasis };
type Pick0 = { id: string; code: string; nameAr: string; nameEn: string | null; number: string; date: string; amount: number; tax: number; /** less than `left`: its account was credited by hand */ available: number | null; currency: string; amountCurrency: number };
type Chosen = Pick & { typed: string; shares: Record<string, string> };
/** What the window showed when its request went: a page reloaded shows it again, and it stands still until that request is judged. */
type View = { chosen: Chosen[]; weights: Record<string, string>; date: string; notes: string; reason: string; lines: ShareLine[] };

const ZERO = BigInt(0);
const cents = (v: string) => parseUnits(typed(v), 2) ?? ZERO;
const two = (v: bigint) => money(unitsToFixed(v, 2));
const pickOf = (e: OpenExpense): Pick => ({ id: e.journalLineId, code: e.code, nameAr: e.nameAr, nameEn: e.nameEn, number: e.number, date: e.date, amount: e.amount, tax: e.tax, available: e.available < e.remaining ? e.available : null, left: e.remaining, basis: e.basis, currency: e.currency, amountCurrency: e.amountCurrency });
const BASES: SourceBasis[] = ["value", "quantity", "weight", "manual"];

function usePress({ send, pending, lost, earlier }: ClaimRequests, item?: (id: string) => string | undefined) {
  const t = useTranslations("purchases.distributions");
  const tr = useTranslations("purchases.distributions.errors");
  const te = useTranslations("errors");
  const [errors, setErrors] = useErrorState<DistributionErrors>(NO_DISTRIBUTION_ERRORS);
  async function press<B extends { companyId: string; requestId: string }, T>(make: (requestId: string) => B, view: object, call: (body: B) => Promise<ActionResult<T>>, done: (res: Extract<ActionResult<T>, { ok: true }>) => unknown) {
    setErrors(NO_DISTRIBUTION_ERRORS);
    const was = await send(make, view, call);
    if (!was || was.said) return;
    const { res, stale } = was;
    if (res?.ok) return done(res);
    if (stale) return setErrors({ ...NO_DISTRIBUTION_ERRORS, form: te("staleVersion") });
    if (!res || res.code === "UNKNOWN") return setErrors({ ...NO_DISTRIBUTION_ERRORS, form: t("lost") });
    setErrors(distributionErrorsOf(tr, te, res, item));
  }
  /** refused since by an answer that does not deny it (the session is over): that it may have been recorded is still said */
  const still = lost && errors.form !== t("lost") ? <Alert tone="warning">{t("lost")}</Alert> : null;
  return { press, pending, lost, errors, setErrors, earlier, still };
}

/** «وزّع مصروفًا»: expenses already recorded, each shared over the goods of the shipment by its own way. With `row`, its edit: the old one is taken back and this one written, both today. */
export function DistributeDialog({ at, row, requests, fresh, open, onClose, onAfresh, onDone }: Common & { row?: DistributionRow; /** of an expense recorded from here */ fresh: ClaimRequests }) {
  const t = useTranslations("purchases.distributions");
  const ui = useUiMessages();
  const en = useLocale() === "en";
  const notify = useNotify();
  const was = requests.kept?.view as View | undefined;
  const [lines, setLines] = useState<ShareLine[] | null>(was?.lines ?? null);
  const [list, setList] = useState<UnallocatedReport | null>(null);
  const [failed, setFailed] = useState(false);
  const [search, setSearch] = useState("");
  const [finding, setFinding] = useState(false);
  const { press, pending, lost, errors, setErrors, earlier, still } = usePress(requests);
  /** the expenses of the distribution under edit: its own part of each is given back first */
  const [own] = useState<Chosen[]>(() => (row?.sources ?? []).flatMap((s) => (s.hidden ? [] : [{ id: s.journalLineId, code: s.code, nameAr: s.nameAr, nameEn: s.nameEn, number: s.number, date: s.date, amount: s.debit, tax: s.tax, available: null, currency: "SDG", amountCurrency: s.debit,
    left: Number((s.remaining + s.amount).toFixed(2)), basis: s.basis, typed: s.amount.toFixed(2), shares: s.basis === "manual" ? Object.fromEntries(s.shares.map((h) => [h.invoiceLineId, h.amount.toFixed(2)])) : {} }])));
  const [chosen, setChosen] = useState<Chosen[]>(was?.chosen ?? own);
  const [weights, setWeights] = useState<Record<string, string>>(was?.weights ?? {});
  const [date, setDate] = useState(was?.date ?? "");
  const [notes, setNotes] = useState(was?.notes ?? row?.notes ?? "");
  const [reason, setReason] = useState(was?.reason ?? "");
  const cash = useNegativeCash();
  /** the part that records a new expense; one that may have been recorded brings it back */
  const [adding, setAdding] = useState(fresh.lost);
  /** recorded from here, by the line of each, with the rate of a dollar one: they stand whether or not they are distributed now */
  const [recorded, setRecorded] = useState<Record<string, string | null>>({});

  const { companyId, invoiceId } = at;
  const replacing = row?.id;
  const read = useCallback(async () => {
    const res = await distributionFormAction({ companyId, invoiceId, ...(replacing ? { replacing } : {}) }).catch(() => undefined);
    if (!res?.ok) return setFailed(true);
    setFailed(false);
    setLines(res.data.lines);
    setList(res.data.expenses);
  }, [companyId, invoiceId, replacing]);
  // what the window needs is read when it opens; a request that may have been recorded brings its own
  const ready = lines !== null;
  useEffect(() => { if (!ready) void Promise.resolve().then(read); }, [ready, read]);
  async function find() {
    setFinding(true);
    const res = await findExpensesAction({ companyId, search: search.trim() }).catch(() => undefined);
    setFinding(false);
    if (res?.ok) setList(res.data); else setFailed(true);
  }

  const name = (e: Pick0) => (en && e.nameEn ? e.nameEn : e.nameAr);
  const offered: Pick[] = [...own, ...(list?.rows ?? []).filter((e) => !own.some((o) => o.id === e.journalLineId)).map(pickOf)].filter((e) => !chosen.some((c) => c.id === e.id));
  const touch = () => { if (errors !== NO_DISTRIBUTION_ERRORS) setErrors(NO_DISTRIBUTION_ERRORS); };
  const patch = (id: string, p: Partial<Chosen>) => { touch(); setChosen((cs) => cs.map((c) => (c.id === id ? { ...c, ...p } : c))); };
  function add(id: string) {
    const e = offered.find((x) => x.id === id);
    if (!e) return;
    touch();
    const back = own.find((o) => o.id === id);
    setChosen((cs) => [...cs, back ?? { ...e, typed: (e.available && e.available > 0 ? e.available : e.left).toFixed(2), shares: {} }]);
  }

  /** it stands from now on, whatever becomes of this window; all of it joins the distribution, by its account's way */
  function joined({ answer: a, account, typed: amount }: Recorded) {
    touch();
    setAdding(false);
    const rate = a.currency === "USD" ? String(a.exchange_rate) : null;
    setRecorded((rs) => ({ ...rs, [a.journal_line_id]: rate }));
    // said on the page when the window is closed; in the window its line says that it stands
    notify.success(`${t("newRecorded", { number: a.document.number })}${rate ? ` ${t("newAtRate", { rate })}` : ""}`, { doc: docOf(companyId, a), testId: "new-expense-saved" });
    setChosen((cs) => (cs.some((c) => c.id === a.journal_line_id) ? cs : [...cs, { id: a.journal_line_id, code: account.code, nameAr: account.nameAr, nameEn: account.nameEn, number: a.document.number, date: a.date, amount: a.amount, tax: a.tax, available: null,
      left: a.amount, basis: account.basis, currency: a.currency, amountCurrency: Number(amount), typed: a.amount.toFixed(2), shares: {} }]));
  }

  // ---------------------------------------------------------------- the goods, as the server will share
  const goods = lines ?? [];
  const live = goods.filter(kept);
  const weighed = goods.map((l) => (weights[l.id] === undefined ? l : { ...l, weight: typed(weights[l.id]) }));
  const byWeight = chosen.some((c) => c.basis === "weight");
  const parts = chosen.map((c) => (c.basis === "manual" ? new Map(live.map((l) => [l.id, cents(c.shares[l.id] ?? "")])) : shareOut(cents(c.typed), weighed, c.basis)));
  const shareOf = (id: string) => parts.reduce((s, p) => s + (typeof p === "string" ? ZERO : p.get(id) ?? ZERO), ZERO);
  const unknown = parts.some((p) => typeof p === "string");
  const total = chosen.reduce((s, c) => s + cents(c.typed), ZERO);

  /** what can be said before it is sent, in the server's words */
  function wrong(): DistributionErrors | null {
    const say: Record<number, string> = {};
    chosen.forEach((c, i) => {
      if (!/^\d+(\.\d{1,2})?$/.test(typed(c.typed)) || cents(c.typed) <= ZERO) say[i + 1] = t("errors.sources.invalid_amount");
      else if (live.length > 0 && parts[i] === "basis") say[i + 1] = t("errors.sources.no_basis");
      else if (live.length > 0 && c.basis === "manual") {
        const sum = [...(parts[i] as Map<string, bigint>).values()].reduce((s, v) => s + v, ZERO);
        if (sum !== cents(c.typed)) say[i + 1] = t("errors.sources.sum_mismatch", { sum: two(sum), amount: two(cents(c.typed)) });
      }
    });
    const heavy = byWeight ? weighed.filter((l) => kept(l) && !(Number(l.weight) > 0)).map((l) => t("errors.weights.weight_required", { item: l.itemName })) : [];
    const form = chosen.length === 0 ? t("chooseOne") : heavy.length > 0 ? heavy.join(" · ") : null;
    const noReason = row && reason.trim() === "" ? t("errors.reason.required") : undefined;
    return form || noReason || Object.keys(say).length > 0 ? { ...NO_DISTRIBUTION_ERRORS, form, lines: say, reason: noReason } : null;
  }
  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const bad = lost ? null : wrong();
    if (bad) return setErrors(bad);
    return press((requestId) => ({
      companyId, requestId, invoiceId, ...(at.noteId ? { receiptNoteId: at.noteId } : {}), ...(date && !row ? { date } : {}), ...(notes.trim() ? { notes: notes.trim() } : {}),
      sources: chosen.map((c) => ({ journalLineId: c.id, amount: typed(c.typed), basis: c.basis, ...(c.basis === "manual" ? { shares: live.filter((l) => cents(c.shares[l.id] ?? "") > ZERO).map((l) => ({ invoiceLineId: l.id, amount: typed(c.shares[l.id]) })) } : {}) })),
      ...(byWeight ? { weights: live.filter((l) => weights[l.id] !== undefined && Number(typed(weights[l.id])) > 0).map((l) => ({ invoiceLineId: l.id, weightKg: typed(weights[l.id]) })) } : {}),
      ...(row ? { replaces: { distributionId: row.id, reason: reason.trim() } } : {}),
    }), { chosen, weights, date, notes, reason, lines: goods } satisfies View, postDistributionAction, (res) => {
      const d = res.data as unknown as { number: string; status: string; transit: number; inventory: number; cogs: number; loss: number };
      onClose();
      if (d.status === "cancelled") notify.warning(t("cancelledSince", { number: d.number }), byName(d.number), { op: "again" });
      else notify.success(`${t(row ? "edited" : "posted", { number: d.number })} ${d.loss > 0 ? t("wentToLoss", { loss: money(d.loss) }) : t("wentTo", { transit: money(d.transit), inventory: money(d.inventory), cogs: money(d.cogs) })}`, { doc: ofThisPage(at.invoiceId, d.number), testId: "distribution-saved" });
      onAfresh();
      onDone();
    });
  }

  const manual = chosen.filter((c) => c.basis === "manual");
  return (
    <>
    <FormDialog open={open} wide title={row ? t("editTitle", { number: row.number }) : t("title")} description={t(row ? "editIntro" : "intro")} onClose={onClose} onSubmit={submit} pending={pending} stall={{ message: ui.stalled }}
      error={errors.form ?? (row ? errors.date : undefined)} refusal={errors.refusal} submitLabel={t(row ? "editSubmit" : "submit")} cancelLabel={t("back")} submitDisabled={!ready || adding}>
      {still}
      <RecordedBefore answer={earlier} />
      {failed ? <Alert tone="warning" action={<Button onClick={() => void read()}>{t("again")}</Button>}>{t("notRead")}</Alert> : null}
      {!ready && !failed ? <Text variant="meta">{t("reading")}</Text> : null}
      {ready ? (
        <>
          <Heading>{t("expenses")}</Heading>
          {list && list.count === 0 && own.length === 0 && chosen.length === 0 && !adding ? <Alert tone="info">{t("none")}</Alert> : null}
          {!lost && offered.length > 0 ? (
            <SearchSelect label={t("pick")} value="" onChange={add} messages={ui.select} placeholder={t("pickHint")}
              options={offered.map((e) => ({ value: e.id, label: `${name(e)} · ${day(e.date)} · ${t("leftOf", { left: money(e.left) })}`, hint: e.number, keywords: `${e.code} ${e.nameAr} ${e.nameEn ?? ""}` }))} />
          ) : null}
          {!lost && list && (list.count > list.rows.length || search !== "") ? (
            <Line end>
              <TextInput label={t("findMore", { shown: list.rows.length, count: list.count })} value={search} maxLength={100} onChange={(e) => setSearch(e.target.value)} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); void find(); } }} />
              <Button pending={finding} onClick={() => void find()}>{t("find")}</Button>
            </Line>
          ) : null}
          {adding ? <NewExpense at={at} requests={fresh} ask={cash.ask} onRecorded={joined} onClose={() => setAdding(false)} />
            : !lost ? <Line><Button icon="plus" onClick={() => setAdding(true)}>{t("newExpense")}</Button></Line> : null}
          {chosen.length > 0 ? (
            <DataTable label={t("expenses")} rows={chosen} rowKey={(c) => c.id} editable gridFrom="md" errorSummary={ui.tableErrors} rowError={(c) => errors.lines[chosen.indexOf(c) + 1]} rowAttrs={(c) => ({ "data-testid": `source-${c.code}` })}
              footer={{ kind: t("sum"), typed: <bdi dir="ltr" data-testid="distribution-total">{two(total)}</bdi> }} columns={[
                { key: "kind", header: t("kind"), kind: "name", cell: (c) => <div><bdi>{name(c)}</bdi><Text variant="meta"><bdi dir="ltr">{day(c.date)}</bdi> · <Text variant="code">{c.number}</Text></Text>{c.tax > 0 ? <Text variant="meta">{t("taxApart", { tax: money(c.tax) })}</Text> : null}{c.available !== null ? <Text variant="meta">{t("availableLess", { available: money(c.available) })}</Text> : null}{recorded[c.id] === undefined ? null : <Text variant="meta" testId="expense-recorded">{t("newStands")}{recorded[c.id] ? ` ${t("newAtRate", { rate: recorded[c.id]! })}` : ""}</Text>}</div> },
                { key: "amount", header: t("onAccount"), kind: "num", cell: (c) => <div><bdi dir="ltr">{money(c.amount)}</bdi>{c.currency === "USD" ? <Text variant="meta"><bdi dir="ltr">{money(c.amountCurrency, "USD")}</bdi></Text> : null}</div> },
                { key: "left", header: t("left"), kind: "num", cell: (c) => <bdi dir="ltr">{money(c.left)}</bdi> },
                { key: "typed", header: t("amount"), kind: "num", size: "m", cell: (c) => <CellInput label={t("amountOf", { kind: name(c), number: c.number })} value={c.typed} disabled={lost} inputMode="decimal" dir="ltr" onChange={(e) => patch(c.id, { typed: e.target.value })} /> },
                { key: "basis", header: t("basis"), size: "m", cell: (c) => <Select label={t("basisOf", { kind: name(c), number: c.number })} labelHidden value={c.basis} disabled={lost} onChange={(e) => patch(c.id, { basis: e.target.value as SourceBasis })} options={BASES.map((b) => ({ value: b, label: t(`by.${b}`) }))} /> },
                { key: "off", header: t("actions"), kind: "actions", hidden: lost, cell: (c) => <Button variant="ghost" onClick={() => { touch(); setChosen((cs) => cs.filter((x) => x.id !== c.id)); }}>{t("remove")}</Button> },
              ]} />
          ) : null}
          {live.length === 0 ? <Alert tone="warning">{t("nothingKept")}</Alert> : (
            <>
              <Heading>{t("goods")}</Heading>
              <Text variant="meta">{t("goodsHint")}</Text>
              <DataTable label={t("goods")} rows={live} rowKey={(l) => l.id} editable gridFrom="lg" rowAttrs={(l) => ({ "data-testid": `share-${live.indexOf(l) + 1}` })}
                footer={{ item: t("sum"), share: <bdi dir="ltr">{two(live.reduce((s, l) => s + shareOf(l.id), ZERO))}</bdi> }} columns={[
                  { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
                  { key: "qty", header: t("qtyKept"), kind: "num", cell: (l) => <bdi dir="ltr">{`${qty(perUnit(l.u, l.factor))} ${l.unitName}`}</bdi> },
                  { key: "weight", header: t("weight"), kind: "num", size: "s", hidden: !byWeight, cell: (l) => <><CellInput label={t("weightOf", { item: l.itemName })} value={weights[l.id] ?? l.weight ?? ""} disabled={lost} inputMode="decimal" dir="ltr" onChange={(e) => { touch(); setWeights((w) => ({ ...w, [l.id]: e.target.value })); }} /><Text variant="meta"><bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi></Text></> },
                  ...manual.map((c) => ({ key: `m-${c.id}`, header: t("shareOfExpense", { kind: name(c), number: c.number }), kind: "num" as const, size: "s" as const, cell: (l: ShareLine) => <CellInput label={t("shareOf", { item: l.itemName, kind: name(c), number: c.number })} value={c.shares[l.id] ?? ""} disabled={lost} inputMode="decimal" dir="ltr" onChange={(e) => patch(c.id, { shares: { ...c.shares, [l.id]: e.target.value } })} /> })),
                  { key: "before", header: t("before"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.before)}</bdi> },
                  { key: "share", header: t("share"), kind: "num", cell: (l) => <bdi dir="ltr">{unknown ? "—" : two(shareOf(l.id))}</bdi> },
                  { key: "after", header: t("after"), kind: "num", cell: (l) => <bdi dir="ltr">{unknown ? "—" : two(cents(l.before) + shareOf(l.id))}</bdi> },
                  { key: "unit", header: t("perUnit"), kind: "num", cell: (l) => <bdi dir="ltr">{unknown ? "—" : two(unitCost(l, cents(l.before) + shareOf(l.id)))}</bdi> },
                ]} />
            </>
          )}
        </>
      ) : null}
      {row ? <><Text>{t("dateToday")}</Text><TextInput label={t("editReason")} value={reason} required maxLength={400} disabled={lost} error={errors.reason} onChange={(e) => { touch(); setReason(e.target.value); }} /></> : (
        <>
          <DateInput label={t("date")} value={date} onChange={(v) => { touch(); setDate(v); }} messages={ui.date} disabled={lost} hint={t("dateHint")} error={errors.date} />
          {errors.firstOpen ? <Line><Button onClick={() => { setDate(errors.firstOpen!); setErrors(NO_DISTRIBUTION_ERRORS); }}>{t("useDay", { date: day(errors.firstOpen) })}</Button></Line> : null}
        </>
      )}
      <TextInput label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={400} disabled={lost} error={errors.notes} />
    </FormDialog>
    {cash.dialog}
    </>
  );
}
/** base units in the line's unit */
const perUnit = (u: string, factor: string) => unitsToFixed(roundDiv((parseUnits(u, 6) ?? ZERO) * BigInt(1_000_000), parseUnits(factor, 6) ?? BigInt(1_000_000)), 6);
/** of one unit of the line, in piastres */
const unitCost = (l: ShareLine, cost: bigint) => roundDiv(cost * (parseUnits(l.factor, 6) ?? ZERO), parseUnits(l.u, 6) ?? BigInt(1));

/** What a distribution used whole, of the kinds that may be cancelled after it; a voucher only for who may record one. */
export function wholeDocs(row: DistributionRow, vouchers: boolean): { type: ExpenseDoc["type"]; id: string }[] {
  const out = row.sources.flatMap((s) => (!s.hidden && s.amount === s.debit && (s.sourceType === "purchase_expense" || (s.sourceType === "voucher" && vouchers)) ? [{ type: s.sourceType, id: s.sourceId } as const] : []));
  return out.filter((d, i) => out.findIndex((x) => x.id === d.id) === i);
}

/** «ألغِ التوزيع», with a reason: each part comes back from where it is now, and the expense waits to be distributed again. */
export function CancelDistributionDialog({ at, row, requests, open, onClose, onAfresh, onDone }: Common & { row: DistributionRow }) {
  const t = useTranslations("purchases.distributions");
  const ui = useUiMessages();
  const notify = useNotify();
  const { press, pending, lost, errors, earlier, still } = usePress(requests);
  const was = requests.kept?.view as { reason: string; too?: ExpenseDoc[] } | undefined;
  const [reason, setReason] = useState(was?.reason ?? "");
  /** its expenses that this distribution alone used whole, a voucher or a supplier's bill: each may go with it. Never a journal by hand */
  const [docs, setDocs] = useState<ExpenseDoc[]>(was?.too ?? []);
  const [too, setToo] = useState<string[]>((was?.too ?? []).map((d) => d.id));
  const ids = useDocumentRequestId();
  const { companyId } = at;
  const [whole] = useState(() => (lost ? [] : wholeDocs(row, at.may.pay)));
  useEffect(() => {
    if (whole.length > 0) void expenseDocsAction({ companyId, docs: whole }).then((res) => { if (res?.ok) setDocs(res.data.filter((d) => d.status === "posted")); }, () => undefined);
  }, [companyId, whole]);
  /** after the distribution is cancelled, one by one: what is refused, or not answered, is said with its link */
  async function alsoCancel(list: ExpenseDoc[]) {
    for (const d of list) {
      const href = carryBranch(`/${companyId}/${d.type === "voucher" ? "accounting/vouchers" : "purchases/expenses"}/${d.id}`, window.location.search), doc = { id: d.id, label: d.number, href };
      const res = await (d.type === "voucher" ? cancelVoucherAction({ companyId, voucherId: d.id, reason: reason.trim() }) : cancelImportExpenseAction({ companyId, expenseId: d.id, reason: reason.trim(), requestId: ids.get() })).catch(() => undefined);
      ids.reset(); // each of them is a request of its own, and none goes again from here
      if (res?.ok) notify.success(t("expenseCancelledToo", { number: d.number }), { doc, testId: "expense-cancelled-too" });
      else notify.warning(t(!res || res.code === "UNKNOWN" ? "expenseUnsure" : "expenseStays", { number: d.number }), doc, { op: "stays", action: <Link href={href}>{t("openExpense")}</Link> });
    }
  }
  function run() {
    const list = docs.filter((d) => too.includes(d.id));
    return press((requestId) => ({ companyId, distributionId: row.id, reason: reason.trim(), requestId }), { reason, too: list }, cancelDistributionAction, async () => {
      onClose();
      notify.success(t(list.length > 0 ? "cancelledShort" : "cancelledNow", { number: row.number }), { doc: ofThisPage(at.invoiceId, row.number), testId: "distribution-cancelled" });
      await alsoCancel(list);
      onAfresh();
      onDone();
    });
  }
  /** what it used and is not cancelled with it waits to be distributed again */
  const going = (id: string) => docs.some((d) => d.id === id && !d.paid) && too.includes(id);
  const waiting = row.sources.filter((s) => s.hidden || !going(s.sourceId)).length;
  return (
    <ConfirmDialog open={open} tone="danger" title={t("cancelTitle", { number: row.number })} onClose={onClose} onConfirm={run} pending={pending} stall={{ message: ui.stalled }} confirmLabel={t("expenseCancel")} cancelLabel={t("back")}
      reason={{ label: t("why"), value: reason, onChange: (v) => { if (!lost) setReason(v); }, required: true, maxLength: 400, error: errors.reason }} notices={<ErrorAlert error={errors.form} refusal={errors.refusal} />}>
      {still}
      <RecordedBefore answer={earlier} />
      <Text testId="cancel-body">{waiting === row.sources.length ? t("cancelBody", { amount: money(row.amount) }) : t(waiting > 0 ? "cancelBodySome" : "cancelBodyAll")}</Text>
      {docs.map((d) => (d.paid ? <Text key={d.id}>{t("andExpense", { number: d.number })} {t("paidStays")}</Text>
        : <Fragment key={d.id}><RadioGroup legend={t("andExpense", { number: d.number })} name={`too-${d.id}`} value={too.includes(d.id) ? "cancel" : "keep"} disabled={lost || pending} onChange={(v) => setToo((xs) => (v === "cancel" ? [...xs.filter((x) => x !== d.id), d.id] : xs.filter((x) => x !== d.id)))}
          options={[{ value: "keep", label: t("keepExpense") }, { value: "cancel", label: t("cancelExpense") }]} />
          {going(d.id) ? <Text testId="then-cancelled">{t(`thenCancelled.${d.type}`, { number: d.number })}</Text> : null}</Fragment>))}
    </ConfirmDialog>
  );
}
