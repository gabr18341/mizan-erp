"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { Form } from "@/components/ui/Form";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { CellInput, TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ActionResult } from "@/lib/actions/result";
import { carryBranch } from "@/lib/branch/current-branch";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { deliveriesHref, deliveryLine, firstEntry, inLineUnit, noteHref } from "@/lib/inventory/deliveries";
import type { DeliveryEntry } from "@/lib/inventory/deliveries";
import type { DeliveryLine, DeliveryLoad } from "@/types/delivery";
import { useNotify } from "@/lib/hooks/useNotify";
import { postDeliveryAction } from "../../actions";
import { fmtIsoDate, fmtNum, nameOf, unbroken } from "../stock/stock-format";
import { NO_ERRORS } from "../stock/doc-errors";
import type { DocErrors } from "../stock/doc-errors";
import { deliveryErrorsOf } from "./delivery-errors";

/**
 * «سلِّم» (T012): what leaves ONE warehouse of an invoice now, against a numbered note. Each line starts at what is left of it, from the batches that expire
 * first; all of it can be changed. The server judges the rest under the invoice's lock (exceeds_remaining, the stock, the period) and says it on its line.
 * One request id for the form: a second press, or a retry after a lost answer, finds the same note. No price is on this screen, nor in what it was given.
 */
function DeliveryFormBody({ companyId, load, today, warehouseId: asked, preview }: {
  companyId: string; load: DeliveryLoad; /** the company's day, from the server */ today: string; /** the warehouse the way here named */ warehouseId?: string | null;
  /** design previews only: the refusal shown at first */ preview?: ActionResult<never>;
}) {
  const t = useTranslations("inventory.deliveries");
  const te = useTranslations("errors");
  const td = useTranslations("inventory.deliveries.errors");
  const tc = useTranslations("inventory.stock.common");
  const locale = useLocale();
  const ui = useUiMessages();
  const router = useRouter();
  const notify = useNotify();
  const created = useFormCreated();
  const requestIds = useDocumentRequestId();
  const inFlight = useRef(false);
  const [pending, setPending] = useState(false);
  const [warehouseId, setWarehouseId] = useState(() => (load.warehouses.find((w) => w.warehouseId === asked) ?? load.warehouses[0]).warehouseId);
  const [entries, setEntries] = useState<Record<string, DeliveryEntry>>({});
  const [date, setDate] = useState(today);
  const [receiver, setReceiver] = useState("");
  const [notes, setNotes] = useState("");
  const [problem, setProblem] = useState<string | null>(null);
  const items = new Map(load.warehouses.flatMap((w) => w.lines.map((l) => [l.itemId, nameOf(l, locale)] as const)));
  const say = (res: ActionResult<unknown>, sent: string[]) => deliveryErrorsOf(td, te, res, { today, item: (id) => items.get(id), line: (n) => { const l = all.find((x) => x.invoiceLineId === sent[n - 1]); return l && nameOf(l, locale); } });
  const all = load.warehouses.flatMap((w) => w.lines);
  const lines = load.warehouses.find((w) => w.warehouseId === warehouseId)!.lines;
  const [errors, setErrors] = useState<DocErrors>(() => (preview ? say(preview, lines.map((l) => l.invoiceLineId)) : NO_ERRORS));
  /** the lines as sent with the last refusal: an error names the n-th of them */
  const [sent, setSent] = useState<string[]>(() => (preview ? lines.map((l) => l.invoiceLineId) : []));
  const entry = (l: DeliveryLine) => entries[l.invoiceLineId] ?? firstEntry(l);
  const read = lines.map((l) => ({ l, r: deliveryLine(l, entry(l)) }));
  const unit = (l: DeliveryLine) => nameOf({ nameAr: l.unitAr, nameEn: l.unitEn }, locale);

  function edited() { setErrors(NO_ERRORS); setProblem(null); }
  const edit = (l: DeliveryLine, next: Partial<DeliveryEntry>) => { edited(); setEntries((x) => ({ ...x, [l.invoiceLineId]: { ...entry(l), ...next } })); };
  const lineError = (l: DeliveryLine) => {
    const r = read.find((x) => x.l === l)!.r;
    const n = sent.indexOf(l.invoiceLineId);
    return r === "invalid" ? t("form.invalid") : r === "over" ? t("form.over", { remaining: fmtNum(l.remaining) }) : n >= 0 ? errors.lines[n + 1] : undefined;
  };

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (inFlight.current) return;
    edited();
    if (read.some((x) => typeof x.r === "string")) return setProblem(t("form.fix"));
    const going = read.flatMap((x) => (x.r && typeof x.r !== "string" ? [x.r] : []));
    if (going.length === 0) return setProblem(t("form.none"));
    inFlight.current = true;
    setPending(true);
    try {
      const res = await postDeliveryAction({ companyId, requestId: requestIds.get(), invoiceId: load.invoiceId, warehouseId, ...(date && date !== today ? { noteDate: date } : {}), receiverName: receiver, notes, lines: going });
      if (res.ok) {
        requestIds.reset();
        created(); // the note exists: this invoice's delivery opens on what is left next time
        const codes = [...new Set(res.warnings.map((w) => w.code))];
        notify.success(t("note.saved"));
        const list = codes.map((c) => t(t.has(`warning.${c}`) ? `warning.${c}` : "warning.other"));
        if (list.length) notify.warning(list.length > 1 ? tc("warningsHead") : list[0], list.length > 1 ? { list } : undefined);
        router.push(carryBranch(noteHref(companyId, res.data.id), window.location.search));
        return; // the button stays blocked while the page changes
      }
      setSent(going.map((g) => g.invoiceLineId));
      if (!requestIds.refused(res)) setErrors(say(res, going.map((g) => g.invoiceLineId)));
    } catch (err) {
      setProblem(te(isStaleActionError(err) ? "staleVersion" : "network"));
    }
    inFlight.current = false;
    setPending(false);
  }

  return (
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={!pending && (Object.keys(entries).length > 0 || receiver.trim() !== "" || notes.trim() !== "")} messages={ui.leave} />
      <Text>{t("form.intro")}</Text>
      {load.unpaid ? <Alert tone="warning">{t("form.unpaid")}</Alert> : null}
      <ErrorAlert error={problem} />
      <RecordedBefore answer={requestIds.earlier} list={deliveriesHref(companyId)} open={(id) => noteHref(companyId, id)} />
      <ErrorAlert error={errors.form} refusal={errors.refusal ?? null} />
      <Card>
        <Stack>
          {load.warehouses.length > 1 ? (
            <SearchSelect label={t("form.warehouse")} hint={t("form.warehouseHint")} messages={ui.select} value={warehouseId} onChange={(v) => { edited(); setSent([]); setWarehouseId(v); }}
              options={load.warehouses.map((w) => ({ value: w.warehouseId, label: nameOf(w, locale) }))} />
          ) : <Text>{t("form.warehouse")}: <bdi>{nameOf(load.warehouses[0], locale)}</bdi></Text>}
          <DataTable label={t("note.lines")} rows={lines} rowKey={(l) => l.invoiceLineId} editable gridFrom="md" rowError={lineError} errorSummary={ui.tableErrors}
            rowAttrs={(l) => ({ "data-testid": `deliver-${l.code}` })} columns={[
              { key: "item", header: t("columns.item"), kind: "name", cell: (l) => <Text as="span"><bdi>{nameOf(l, locale)}</bdi> <Text as="span" variant="code">{unbroken(l.code)}</Text> <Text as="span" variant="meta">{unit(l)}</Text></Text> },
              { key: "sold", header: t("columns.sold"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtNum(l.sold)}</bdi> },
              { key: "delivered", header: t("columns.delivered"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtNum(l.delivered)}</bdi> },
              { key: "remaining", header: t("columns.remaining"), kind: "num", cell: (l) => <bdi dir="ltr">{fmtNum(l.remaining)}</bdi> },
              { key: "now", header: t("columns.now"), kind: "num", size: "s", cell: (l) => {
                const e = entry(l);
                if (!l.trackBatches || l.batches.length === 0) {
                  return (
                    <Stack>
                      <CellInput label={`${t("form.qty")} ${nameOf(l, locale)}`} inputMode="decimal" dir="ltr" value={e.qty} disabled={pending} onChange={(x) => edit(l, { qty: x.target.value })} />
                      <Text variant="meta"><bdi>{t("form.onHand", { qty: fmtNum(inLineUnit(l.onHand, l.factor)) })}</bdi></Text>
                    </Stack>
                  );
                }
                return (
                  <Stack>
                    {l.batches.map((b) => {
                      const name = t("form.batch", { batch: b.batchNo ?? "—", expiry: b.expiryDate ? fmtIsoDate(b.expiryDate) : t("form.noExpiry"), qty: fmtNum(inLineUnit(b.onHand, l.factor)) });
                      return (
                        <Stack key={b.batchId}>
                          <Text variant="meta"><bdi>{name}</bdi></Text>
                          <CellInput label={`${t("form.qty")} ${nameOf(l, locale)} ${name}`} inputMode="decimal" dir="ltr" value={e.batches[b.batchId] ?? ""} disabled={pending}
                            onChange={(x) => edit(l, { batches: { ...e.batches, [b.batchId]: x.target.value } })} />
                        </Stack>
                      );
                    })}
                  </Stack>
                );
              } },
            ]} />
          <Row>
            <DateInput label={t("form.date")} value={date} onChange={(v) => { edited(); setDate(v); }} messages={ui.date} min={load.invoiceDate ?? undefined} max={today} error={errors.fields.doc_date} disabled={pending} />
            <TextInput label={t("form.receiver")} maxLength={120} autoComplete="off" value={receiver} disabled={pending} onChange={(e) => { edited(); setReceiver(e.target.value); }} />
          </Row>
          <TextInput label={t("form.notes")} maxLength={400} value={notes} disabled={pending} onChange={(e) => { edited(); setNotes(e.target.value); }} />
        </Stack>
      </Card>
      <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("form.submitting")}>{t("form.submit")}</Button>
    </Form>
  );
}

/** The form that opens on what is left after each note (FreshForm); a refused or failed one keeps what was typed. */
export function DeliveryForm(props: Parameters<typeof DeliveryFormBody>[0]) {
  return <FreshForm><DeliveryFormBody {...props} /></FreshForm>;
}
