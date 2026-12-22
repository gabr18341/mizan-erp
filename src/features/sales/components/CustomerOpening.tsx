"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { TextInput } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { Heading, SrOnly, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { usePlace } from "@/lib/hooks/usePlace";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { Currency, CustomerOpening as Opening } from "@/types/sales";
import { setCustomerOpeningAction, undoCustomerOpeningAction } from "../actions";
import { EMPTY_OPENING_LINE, MAX_OPENING_LINES, amountProblem, errorsOnRows, openingErrorsOf, openingLines, openingTotal, sentRows } from "../opening-model";
import type { OpeningErrors, OpeningLine } from "../opening-model";
import { day, money } from "./format";

const NONE: OpeningErrors = { form: null, lines: {} };

/**
 * «الرصيد الافتتاحي» of one customer (nav round N4 item 1, audit A16): what he owed before Mizan, entered once (one line per old invoice,
 * or one total) and posted at the first day of the fiscal year (customer_opening_set). A live opening is shown with its lines; the owner
 * may undo it (customer_opening_undo) to enter it again. An advance he paid (a negative amount) is refused by the server (O40) and said
 * plainly. A line without a due date is due after the customer's payment terms (O38).
 */
export function CustomerOpening({ companyId, customer, opening, canSet, isOwner, branches, defaultBranchId, back = null }: {
  companyId: string;
  customer: { id: string; currency: Currency; isCash: boolean; isActive: boolean; paymentTermsDays: number | null };
  opening: Opening | null;
  /** accounting.opening (the RPC checks it at the branch) */
  canSet: boolean;
  isOwner: boolean;
  /** the member's active branches the customer is open to: a choice only with more than one */
  branches: { id: string; name: string }[];
  /** R42: the branch his balance is entered in until another is chosen; null = he is not open to the document's branch: chosen by hand */
  defaultBranchId: string | null;
  /** where a fix link came from (the accounting opening screen, review M9): offered once the opening is saved */
  back?: string | null;
}) {
  const t = useTranslations("sales.customers.opening");
  const to = useTranslations("sales.customers.opening.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const at = usePlace();
  const [branchMissing, setBranchMissing] = useState(false);
  const router = useRouter();
  const form = useActionForm(setCustomerOpeningAction);
  const undo = useActionForm(undoCustomerOpeningAction);
  const requestIds = useDocumentRequestId();
  const busy = useRef(false);
  const [lines, setLines] = useState<OpeningLine[]>([{ ...EMPTY_OPENING_LINE }]);
  const branchOf = useSettledChoice(defaultBranchId ?? "");
  const branchId = branchOf.value;
  const [errors, setErrors] = useState<OpeningErrors>(NONE);
  const [done, setDone] = useState<string | null>(null);
  const [undoOpen, setUndoOpen] = useState(false);
  const [reason, setReason] = useState("");
  const [undoErrors, setUndoErrors] = useState<OpeningErrors>(NONE);
  const cur = customer.currency;
  const total = openingTotal(lines);
  const dirty = lines.some((l) => l.amount.trim() !== "" || l.reference.trim() !== "" || l.dueDate !== "");

  function edit(i: number, patch: Partial<OpeningLine>) {
    setErrors(NONE);
    branchOf.settle();
    setLines((ls) => ls.map((l, j) => (j === i ? { ...l, ...patch } : l)));
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    branchOf.settle();
    if (!branchId && branches.length > 0) return setBranchMissing(true);
    setDone(null);
    const sent = openingLines(lines);
    if (sent.length === 0) return setErrors({ form: t("noLines"), lines: {} });
    // to the cent (the server refuses more); the rows are those on screen
    const rows = sentRows(lines);
    const bad = Object.fromEntries(rows.flatMap((r) => (lines[r].amount.trim() !== "" && amountProblem(lines[r].amount) ? [[r + 1, { amount: to("line.amount.invalid") }]] : [])));
    if (Object.keys(bad).length > 0) return setErrors({ form: null, lines: bad });
    // the branch is always named: the server asks for it whenever the company has more than one active branch
    const body = { companyId, customerId: customer.id, ...(branchId ? { branchId } : {}), lines: sent };
    busy.current = true;
    const res = await form.submit({ ...body, requestId: requestIds.get() });
    busy.current = false;
    if (res?.ok) {
      requestIds.reset();
      branchOf.release();
      setLines([{ ...EMPTY_OPENING_LINE }]);
      setErrors(NONE);
      setDone(t("saved"));
      router.refresh();
      return;
    }
    // his opening is recorded already: the page read again shows it in place of the form
    if (requestIds.refused(res)) { router.refresh(); return; }
    const mapped = res ? openingErrorsOf(to, te, res) : NONE;
    // review M2: the server numbers the SENT lines; shown under the rows on screen
    setErrors({ ...mapped, lines: errorsOnRows(mapped.lines, rows) });
  }

  async function confirmUndo() {
    if (!opening) return;
    const res = await undo.submit({ companyId, openingId: opening.id, reason: reason.trim() });
    if (res?.ok) {
      setUndoOpen(false);
      setReason("");
      setUndoErrors(NONE);
      setDone(t("undone"));
      router.refresh();
      return;
    }
    const mapped = res ? openingErrorsOf(to, te, res) : NONE;
    setUndoErrors(mapped);
  }

  const termsHint = customer.paymentTermsDays === null ? t("dueNoTerms") : t("dueTerms", { days: customer.paymentTermsDays });

  return (
    <Card>
      <Stack>
        <Heading>{t("title")}</Heading>
        {done ? <Alert tone="success" action={back ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : undefined}>{done}</Alert> : null}
        {opening ? (
          <>
            <Text>{t("posted", { date: day(opening.entryDate), amount: money(opening.amount, opening.currency) })}</Text>
            <DataTable label={t("linesLabel")} rows={opening.lines} rowKey={(l) => String(l.lineNo)} columns={[
              { key: "ref", header: t("reference"), kind: "name", cell: (l) => (l.reference ? <bdi>{l.reference}</bdi> : "—") },
              { key: "due", header: t("dueDate"), cell: (l) => (l.dueDate ? <bdi dir="ltr">{day(l.dueDate)}</bdi> : termsHint) },
              { key: "amount", header: t("amount"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.amount, opening.currency)}</bdi> },
            ]} />
            {isOwner ? (
              <Actions><Button variant="ghost" onClick={() => { setUndoErrors(NONE); setUndoOpen(true); }}>{t("undo")}</Button></Actions>
            ) : <Text variant="meta">{t("ownerUndoes")}</Text>}
            <ConfirmDialog open={undoOpen} title={t("undoTitle")} onClose={() => setUndoOpen(false)} onConfirm={() => void confirmUndo()}
              confirmLabel={t("undoConfirm")} cancelLabel={c("cancel")} tone="danger" pending={undo.pending}
              notices={undoErrors.form || (undo.requestFailed && undo.error) ? (
                <Alert tone="error" action={<FixLink refusal={undoErrors.refusal} />}>{undoErrors.form ?? undo.error}</Alert>) : null}
              reason={{ label: t("undoReason"), value: reason, onChange: setReason, required: true, error: undoErrors.reason }}>
              <Text>{t("undoWarning")}</Text>
            </ConfirmDialog>
          </>
        ) : customer.isCash ? <Text variant="meta">{t("cashCustomer")}</Text>
          : !canSet ? <Text variant="meta">{t("who")}</Text>
          : !customer.isActive ? <Text variant="meta">{t("inactive")}</Text>
          : (
            <Form onSubmit={submit}>
              <LeaveGuard when={dirty && !form.pending} messages={ui.leave} />
              <Text>{t("intro")}</Text>
              <Text variant="meta">{t("dateNote")} {termsHint} {cur === "USD" ? t("usdNote") : ""}</Text>
              <Text variant="meta">{t("creditNote")}</Text>
              <RecordedBefore answer={requestIds.earlier} />
              {form.requestFailed && form.error ? <Alert tone="error">{form.error}</Alert> : null}
              {errors.form ? <Alert tone="error" action={<FixLink refusal={errors.refusal} />}>{errors.form}</Alert> : null}
              {branches.length > 1 ? (
                <SearchSelect label={t("branch")} messages={ui.select} onSame={branchOf.choose} value={branchId} onChange={(v) => { setErrors(NONE); setBranchMissing(false); branchOf.choose(v); }}
                  placeholder={at.chooseBranch} error={branchMissing && !branchId ? at.chooseBranch : undefined}
                  options={branches.map((b) => ({ value: b.id, label: b.name }))} />
              ) : null}
              {lines.map((l, i) => (
                <Row key={i}>
                  <TextInput label={t("amountN", { n: i + 1, currency: cur })} inputMode="decimal" dir="ltr" autoComplete="off" value={l.amount}
                    onChange={(e) => edit(i, { amount: e.target.value })} error={errors.lines[i + 1]?.amount} />
                  <TextInput label={t("dueDate")} type="date" dir="ltr" value={l.dueDate} onChange={(e) => edit(i, { dueDate: e.target.value })}
                    error={errors.lines[i + 1]?.dueDate} />
                  <TextInput label={t("reference")} maxLength={60} value={l.reference} onChange={(e) => edit(i, { reference: e.target.value })}
                    error={errors.lines[i + 1]?.reference} />
                  {lines.length > 1 ? (
                    <Button variant="ghost" type="button" onClick={() => { setErrors(NONE); setLines((ls) => ls.filter((_, j) => j !== i)); }}>
                      {t("removeLine")}<SrOnly> {i + 1}</SrOnly>
                    </Button>
                  ) : null}
                </Row>
              ))}
              {lines.length < MAX_OPENING_LINES ? (
                <Actions><Button type="button" variant="ghost" icon="plus" onClick={() => setLines((ls) => [...ls, { ...EMPTY_OPENING_LINE }])}>{t("addLine")}</Button></Actions>
              ) : null}
              {total !== null ? <Text>{t("total", { amount: money(total, cur) })}</Text> : null}
              <Button variant="primary" type="submit" pending={form.pending}>{t("submit")}</Button>
            </Form>
          )}
      </Stack>
    </Card>
  );
}
