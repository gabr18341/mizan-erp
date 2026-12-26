"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { Alert, ErrorAlert, WarningAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { money } from "@/features/sales/components/format";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { usePlace } from "@/lib/hooks/usePlace";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { createAdvanceAction } from "../actions";
import { addMonths, installmentSchedule, typed, wholeNumber } from "../hr-model";
import { NO_HR_ERRORS, hrErrorsOf } from "./hr-errors";
import type { HrErrors } from "./hr-errors";
import { carryBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

/**
 * «اصرف سلفة» (PRD 06 §4, H6): paid now from a pound box (a payment voucher with the employee as party, Dr 1151), deducted from his
 * salary in installments from a month. The schedule is shown before it is sent (the server's rule: equal parts to the cent, the rest on
 * the last). One request id per advance on the screen: a press after a lost answer finds the same advance (replayed), or is told what was paid.
 */
function AdvanceFormBody({ companyId, employees, boxes, place, month, initialEmployee }: {
  companyId: string; employees: { value: string; label: string }[];
  boxes: { value: string; label: string; branchId: string }[];
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  month: string; initialEmployee?: string;
}) {
  const created = useFormCreated();
  const t = useTranslations("hr.advance");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const at = usePlace(place);
  const router = useRouter();
  const notify = useNotify();
  const ids = useDocumentRequestId();
  const busy = useRef(false);
  const [employeeId, setEmployeeId] = useState(employees.some((e) => e.value === initialEmployee) ? initialEmployee! : "");
  const [amount, setAmount] = useState("");
  const [mode, setMode] = useState<"count" | "amount">("count");
  const [count, setCount] = useState("1");
  const [each, setEach] = useState("");
  const [start, setStart] = useState(addMonths(month, 1));
  const boxOf = useSettledChoice(boxes.find((b) => b.branchId === place.branchId)?.value ?? "");
  const boxId = boxOf.value;
  const [notes, setNotes] = useState("");
  const [errors, setErrors] = useErrorState<HrErrors>(NO_HR_ERRORS);
  const [lost, setLost] = useErrorState(false);
  const [pending, setPending] = useState(false);
  const cash = useNegativeCash();
  const preview = installmentSchedule({ amount, startMonth: start, ...(mode === "count" ? { installments: count } : { installmentAmount: each }) });
  const months = Array.from({ length: 25 }, (_, k) => addMonths(month, k));
  const edited = () => { setErrors(NO_HR_ERRORS); setLost(false); };

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    edited();
    boxOf.settle();
    if (!boxId) return setErrors({ ...NO_HR_ERRORS, fields: { cash_account_id: at.chooseBox } });
    if (!employeeId) return setErrors({ ...NO_HR_ERRORS, fields: { employee_id: t("employeeRequired") } });
    if (!preview.ok) return setErrors({ ...NO_HR_ERRORS, fields: { [preview.field]: t(`invalid.${preview.field}`) } });
    const body = {
      employeeId, amount: typed(amount), startMonth: start, cashAccountId: boxId, ...(notes.trim() ? { notes: notes.trim() } : {}),
      ...(mode === "count" ? { installments: wholeNumber(count, 60) ?? 1 } : { installmentAmount: typed(each) }),
    };
    busy.current = true;
    setPending(true);
    let stale = false;
    const res = await cash.ask(createAdvanceAction)({ companyId, ...body, requestId: ids.get() })
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    busy.current = false;
    setPending(false);
    if (res?.ok) {
      ids.reset();
      created();
      const d = res.data as { id?: unknown; number?: unknown } | null;
      notify.success(t("done", { number: String(d?.number ?? "") }), { testId: "advance-done" });
      router.push(carryBranch(`/${companyId}/hr/advances/${String(d?.id ?? "")}`, window.location.search));
      return;
    }
    if (!res) { setLost(!stale); if (stale) setErrors({ ...NO_HR_ERRORS, form: te("staleVersion") }); return; }
    if (ids.refused(res)) return;
    setErrors(hrErrorsOf(th, te, res, ["employee_id", "amount", "installments", "installment_amount", "start_month", "cash_account_id"]));
  }

  return (
    <Card>
      <Form onSubmit={submit}>
        <LeaveGuard when={amount.trim() !== "" && !pending} messages={ui.leave} />
        <RecordedBefore answer={ids.earlier} list={`/${companyId}/hr/advances`} open={(id) => `/${companyId}/hr/advances/${id}`} />
        {lost ? <WarningAlert testId="lost-answer">{t("lost")}</WarningAlert> : null}
        <ErrorAlert error={errors.form} refusal={errors.refusal} testId="hr-error" />
        <SearchSelect label={t("employee")} options={employees} messages={ui.select} value={employeeId} onChange={(v) => { edited(); setEmployeeId(v); }}
          placeholder={t("pickEmployee")} error={errors.fields.employee_id} />
        <TextInput label={t("amount")} inputMode="decimal" dir="ltr" autoComplete="off" value={amount} onChange={(e) => { edited(); boxOf.settle(); setAmount(e.target.value); }}
          error={errors.fields.amount} data-testid="advance-amount" />
        <RadioGroup legend={t("how")} name="advance-mode" value={mode} onChange={(v) => { edited(); setMode(v as "count" | "amount"); }}
          options={[{ value: "count", label: t("byCount") }, { value: "amount", label: t("byAmount") }]} />
        {mode === "count" ? (
          <TextInput label={t("installments")} hint={t("installmentsHint")} inputMode="numeric" dir="ltr" autoComplete="off" value={count}
            onChange={(e) => { edited(); setCount(e.target.value); }} error={errors.fields.installments} data-testid="advance-count" />
        ) : (
          <TextInput label={t("installmentAmount")} inputMode="decimal" dir="ltr" autoComplete="off" value={each} onChange={(e) => { edited(); boxOf.settle(); setEach(e.target.value); }}
            error={errors.fields.installment_amount} />
        )}
        <Select label={t("startMonth")} value={start} onChange={(e) => { edited(); setStart(e.target.value); }} error={errors.fields.start_month}
          options={months.map((m) => ({ value: m, label: m }))} />
        <Select label={t("box")} hint={at.boxHint(boxId, boxes) ?? t("boxHint")} value={boxId} onChange={(e) => { edited(); boxOf.choose(e.target.value); }} error={errors.fields.cash_account_id} 
          options={[...(boxId || boxes.length === 0 ? [] : [{ value: "", label: at.chooseBox }]), ...boxes.map((b) => ({ value: b.value, label: at.label(b.label, b.branchId) }))]} />
        {boxes.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "cash" }} />}>{t("noBox")}</Alert> : null}
        <TextInput label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={500} />
        <Stack>
          <Heading>{t("schedule")}</Heading>
          {preview.ok ? (
            <DataTable label={t("schedule")} rows={preview.parts.map((p, i) => ({ ...p, n: i + 1 }))} rowKey={(p) => String(p.n)} columns={[
              { key: "n", header: t("seq"), cell: (p) => <bdi dir="ltr">{p.n}</bdi> },
              { key: "month", header: t("month"), cell: (p) => <bdi dir="ltr">{p.month}</bdi> },
              { key: "amount", header: t("installment"), kind: "num", cell: (p) => <bdi dir="ltr">{money(p.amount)}</bdi> },
            ]} />
          ) : <Text variant="meta">{t("scheduleHint")}</Text>}
        </Stack>
        <Actions>
          <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("paying")} disabled={boxes.length === 0} data-testid="advance-submit">{t("submit")}</Button>
        </Actions>
      </Form>
      {cash.dialog}
    </Card>
  );
}

/** AdvanceForm that opens empty on the next visit after a successful create (FreshForm, final fix wave 2). */
export function AdvanceForm(props: Parameters<typeof AdvanceFormBody>[0]) {
  return <FreshForm><AdvanceFormBody {...props} /></FreshForm>;
}
