"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useEffectEvent, useRef, useState } from "react";
import type { FormEvent } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { Form } from "@/components/ui/Form";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { CellInput, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ActionResult } from "@/lib/actions/result";
import { carryBranch } from "@/lib/branch/current-branch";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useNotify } from "@/lib/hooks/useNotify";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { firstPart, receiptHref, receiptParts, receiptsHref, restIn } from "@/lib/inventory/receipts";
import type { ReceiptPart } from "@/lib/inventory/receipts";
import type { PriceSuggestion } from "@/types/purchases";
import type { ReceiptLine, ReceiptLoad } from "@/types/receipt";
import { postReceiptAction } from "../../actions";
import { NO_ERRORS } from "../stock/doc-errors";
import type { DocErrors } from "../stock/doc-errors";
import { fmtIsoDate, fmtNum, nameOf, unbroken } from "../stock/stock-format";
import { receiptErrorsOf } from "./receipt-errors";

const PriceSuggestions = lazyRetry(() => import("@/features/purchases/components/PriceSuggestions").then((m) => m.PriceSuggestions));

/**
 * «استلم» (T013): what arrived of ONE warehouse of a purchase now, against a numbered note. Each line starts at all that is left of it; a line may arrive in several
 * units and batches. The server judges under the invoice's lock (the rest, the dates, the period) and says it on its line; what a colleague received meanwhile is read
 * again when the page gets the focus back and after a refusal, and what is typed stays. One request id for the form: a second press, or a retry after a lost answer,
 * finds the same note. No price is on this screen before the note, nor in what it was given; after it, the new sale prices for who may change them.
 */
function ReceiptFormBody({ companyId, load, today, warehouseId: asked, prices, preview }: {
  companyId: string; load: ReceiptLoad; /** the company's day, from the server */ today: string; /** the warehouse the way here named */ warehouseId?: string | null;
  /** who may change sale prices sees what the arrival did to the costs (the server gives it to who sees costs alone) */ prices?: { canEdit: boolean; usdRate: string | null } | null;
  /** design previews only: the refusal shown at first */ preview?: ActionResult<never>;
}) {
  const t = useTranslations("inventory.receipts");
  const te = useTranslations("errors");
  const tr = useTranslations("inventory.receipts.errors");
  const locale = useLocale();
  const ui = useUiMessages();
  const router = useRouter();
  const notify = useNotify();
  const created = useFormCreated();
  const { refresh } = useSettledRefresh();
  const requestIds = useDocumentRequestId();
  const inFlight = useRef(false);
  const nextKey = useRef(0);
  const [pending, setPending] = useState(false);
  const [picked, setPicked] = useState<string | null>(asked ?? null);
  const [parts, setParts] = useState<Record<string, ReceiptPart[]>>({});
  const [date, setDate] = useState(today);
  const [deliveredBy, setDeliveredBy] = useState("");
  const [notes, setNotes] = useState("");
  const [done, setDone] = useState<{ id: string; number: string; suggestions: PriceSuggestion[] } | null>(null);
  const [problem, setProblem] = useErrorState<string | null>(null);
  const warehouse = load.warehouses.find((w) => w.warehouseId === picked) ?? load.warehouses[0];
  const lines = warehouse.lines;
  const all = load.warehouses.flatMap((w) => w.lines);
  const partsOf = (l: ReceiptLine) => parts[l.invoiceLineId] ?? [firstPart(l)];
  const say = (res: ActionResult<unknown>, sent: string[]) => receiptErrorsOf(tr, te, res, { today, item: (id) => { const l = all.find((x) => x.itemId === id); return l && nameOf(l, locale); },
    line: (n) => { const l = all.find((x) => x.invoiceLineId === sent[n - 1]); return l && nameOf(l, locale); } });
  const [errors, setErrors] = useErrorState<DocErrors>(() => (preview ? say(preview, lines.map((l) => l.invoiceLineId)) : NO_ERRORS));
  /** the lines as sent with the last refusal: an error names the n-th of them */
  const [sent, setSent] = useState<string[]>(() => (preview ? lines.map((l) => l.invoiceLineId) : []));
  const [checked, setChecked] = useState(false);
  const read = lines.map((l) => ({ l, r: receiptParts(l, partsOf(l)) }));
  const typed = Object.keys(parts).length > 0 || deliveredBy.trim() !== "" || notes.trim() !== "";

  // a colleague may have received some of it meanwhile
  const back = useEffectEvent(() => { if (!inFlight.current && !done && !preview) refresh(); });
  useEffect(() => {
    const look = () => back();
    window.addEventListener("focus", look);
    return () => window.removeEventListener("focus", look);
  }, []);

  function edited() { setErrors(NO_ERRORS); setProblem(null); }
  const edit = (l: ReceiptLine, key: string, next: Partial<ReceiptPart>) => { edited(); setParts((x) => ({ ...x, [l.invoiceLineId]: partsOf(l).map((p) => (p.key === key ? { ...p, ...next } : p)) })); };
  /** another unit: all that is left stays all that is left, a quantity typed by hand stays as typed */
  const changeUnit = (l: ReceiptLine, p: ReceiptPart, unitId: string) => edit(l, p.key, { unitId, ...(p.qty !== "" && p.qty === restIn(l, p.unitId) ? { qty: restIn(l, unitId) } : {}) });
  const addPart = (l: ReceiptLine) => { edited(); const key = `n${++nextKey.current}`; setParts((x) => ({ ...x, [l.invoiceLineId]: [...partsOf(l), { key, unitId: l.unitId, qty: "", batchNo: "", expiryDate: "" }] })); };
  const dropPart = (l: ReceiptLine, key: string) => { edited(); setParts((x) => ({ ...x, [l.invoiceLineId]: partsOf(l).filter((p) => p.key !== key) })); };
  const unitName = (l: ReceiptLine, id: string) => { const u = l.units.find((x) => x.unitId === id); return u ? nameOf(u, locale) : ""; };
  const lineError = (l: ReceiptLine) => {
    const r = read.find((x) => x.l === l)!.r;
    // a batch not written yet is said when the person sends, not while the page opens
    if (r === "invalid" || r === "over" || r === "twice" || (r === "batch" && checked)) return r === "over" ? t("form.over", { remaining: `${fmtNum(l.remaining)} ${unitName(l, l.unitId)}` }) : t(`form.${r}`);
    const said = sent.flatMap((id, i) => (id === l.invoiceLineId && errors.lines[i + 1] ? [errors.lines[i + 1]] : []));
    return said.length > 0 ? [...new Set(said)].join(" · ") : undefined;
  };

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (inFlight.current) return;
    edited();
    setChecked(true);
    if (read.some((x) => typeof x.r === "string")) return setProblem(t("form.fix"));
    const going = read.flatMap((x) => (typeof x.r === "string" ? [] : x.r));
    if (going.length === 0) return setProblem(t("form.none"));
    inFlight.current = true;
    setPending(true);
    try {
      const res = await postReceiptAction({ companyId, requestId: requestIds.get(), invoiceId: load.invoiceId, warehouseId: warehouse.warehouseId, ...(date && date !== today ? { noteDate: date } : {}), deliveredBy, notes, lines: going });
      if (res.ok) {
        requestIds.reset();
        created(); // the note exists: receiving this purchase opens on what is left next time
        const doc = { id: res.data.id, label: res.data.number, href: carryBranch(receiptHref(companyId, res.data.id), window.location.search) };
        notify.success(t("note.saved"), { doc });
        notify.warnings(res.warnings.map((w) => {
          const d = (w.detail ?? {}) as { item_id?: unknown; expiry_date?: unknown };
          const item = all.find((l) => l.itemId === d.item_id);
          return t(t.has(`warning.${w.code}`) ? `warning.${w.code}` : "warning.other", { item: item ? nameOf(item, locale) : "", expiry_date: typeof d.expiry_date === "string" ? fmtIsoDate(d.expiry_date) : "" });
        }), doc, { op: "post" });
        if (prices && res.data.suggestions.length > 0) { setDone(res.data); inFlight.current = false; setPending(false); return; }
        router.push(doc.href);
        return; // the button stays blocked while the page changes
      }
      setSent(going.map((g) => g.invoiceLineId));
      if (!requestIds.refused(res)) {
        const said = say(res, going.map((g) => g.invoiceLineId));
        setErrors(said);
        // more than is left: read what is left now, and keep what is typed
        if (Object.keys(said.lines).length > 0) refresh();
      }
    } catch (err) {
      setProblem(te(isStaleActionError(err) ? "staleVersion" : "network"));
    }
    inFlight.current = false;
    setPending(false);
  }

  if (done) {
    return (
      <Stack gap="lg">
        <Text testId="receipt-posted">{t("form.posted", { number: done.number })}</Text>
        <Actions><Button variant="primary" href={carryBranch(receiptHref(companyId, done.id), window.location.search)}>{t("form.openNote")}</Button></Actions>
        <PriceSuggestions companyId={companyId} suggestions={done.suggestions} canEdit={!!prices?.canEdit} usdRate={prices?.usdRate ?? null}
          names={new Map(all.flatMap((l) => l.units.map((u) => [`${l.itemId}:${u.unitId}`, `${nameOf(l, locale)} — ${nameOf(u, locale)}`] as const)))} />
      </Stack>
    );
  }
  return (
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={!pending && typed} messages={ui.leave} />
      <Text>{t("form.intro")}</Text>
      <ErrorAlert error={problem} />
      <RecordedBefore answer={requestIds.earlier} list={receiptsHref(companyId)} open={(id) => receiptHref(companyId, id)} />
      <ErrorAlert error={errors.form} refusal={errors.refusal ?? null} />
      <Card>
        <Stack>
          {load.warehouses.length > 1 ? (
            <SearchSelect label={t("form.warehouse")} hint={t("form.warehouseHint")} messages={ui.select} value={warehouse.warehouseId} onChange={(v) => { edited(); setSent([]); setChecked(false); setPicked(v); }}
              options={load.warehouses.map((w) => ({ value: w.warehouseId, label: nameOf(w, locale) }))} />
          ) : <Text>{t("form.warehouse")}: <bdi>{nameOf(warehouse, locale)}</bdi></Text>}
          <DataTable label={t("note.lines")} rows={lines} rowKey={(l) => l.invoiceLineId} editable gridFrom="lg" rowError={lineError} errorSummary={ui.tableErrors}
            rowAttrs={(l) => ({ "data-testid": `receive-${l.code}` })} columns={[
              { key: "item", header: t("columns.item"), kind: "name", cell: (l) => <Text as="span"><bdi>{nameOf(l, locale)}</bdi> <Text as="span" variant="code">{unbroken(l.code)}</Text> <Text as="span" variant="meta">{unitName(l, l.unitId)}</Text></Text> },
              { key: "ordered", header: t("columns.ordered"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtNum(l.ordered)}</bdi> },
              { key: "received", header: t("columns.received"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtNum(l.received)}</bdi> },
              { key: "remaining", header: t("columns.remaining"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtNum(l.remaining)}</bdi> },
              { key: "now", header: t("columns.now"), size: "l", cell: (l) => {
                const name = nameOf(l, locale), ps = partsOf(l);
                return (
                  <Stack>
                    {ps.map((p, i) => {
                      const nth = ps.length > 1 ? ` ${i + 1}` : "";
                      return (
                        <Stack key={p.key}>
                          <Row>
                            <CellInput label={`${t("form.qty")} ${name}${nth}`} inputMode="decimal" dir="ltr" value={p.qty} disabled={pending} onChange={(x) => edit(l, p.key, { qty: x.target.value })} />
                            {l.units.length > 1
                              ? <Select label={`${t("form.unit")} ${name}${nth}`} labelHidden value={p.unitId} disabled={pending} onChange={(x) => changeUnit(l, p, x.target.value)} options={l.units.map((u) => ({ value: u.unitId, label: nameOf(u, locale) }))} />
                              : <Text variant="meta">{unitName(l, p.unitId)}</Text>}
                          </Row>
                          {l.trackBatches ? (
                            <Row>
                              <TextInput label={t("form.batchNo")} dir="ltr" autoComplete="off" maxLength={60} value={p.batchNo} disabled={pending} onChange={(x) => edit(l, p.key, { batchNo: x.target.value })} />
                              <DateInput label={t("form.expiry")} value={p.expiryDate} messages={ui.date} disabled={pending} onChange={(v) => edit(l, p.key, { expiryDate: v })} />
                            </Row>
                          ) : null}
                          {ps.length > 1 ? <Button type="button" variant="ghost" icon="trash" disabled={pending} onClick={() => dropPart(l, p.key)}>{t("form.dropPart", { n: i + 1 })}</Button> : null}
                        </Stack>
                      );
                    })}
                    {l.trackBatches || l.units.length > 1 ? <Button type="button" variant="ghost" icon="plus" disabled={pending} onClick={() => addPart(l)}>{t(l.trackBatches ? "form.addBatch" : "form.addUnit")}</Button> : null}
                  </Stack>
                );
              } },
            ]} />
          <Row>
            <DateInput label={t("form.date")} value={date} onChange={(v) => { edited(); setDate(v); }} messages={ui.date} min={warehouse.earliestDate ?? load.invoiceDate ?? undefined} max={today} error={errors.fields.doc_date} disabled={pending} />
            <TextInput label={t("form.deliveredBy")} maxLength={120} autoComplete="off" value={deliveredBy} disabled={pending} onChange={(e) => { edited(); setDeliveredBy(e.target.value); }} />
          </Row>
          <TextInput label={t("form.notes")} maxLength={400} value={notes} disabled={pending} onChange={(e) => { edited(); setNotes(e.target.value); }} />
        </Stack>
      </Card>
      <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("form.submitting")}>{t("form.submit")}</Button>
    </Form>
  );
}

/** The form that opens on what is left after each note (FreshForm); a refused or failed one keeps what was typed. */
export function ReceiptForm(props: Parameters<typeof ReceiptFormBody>[0]) {
  return <FreshForm><ReceiptFormBody {...props} /></FreshForm>;
}
