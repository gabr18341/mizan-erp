"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert, FieldError } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DateInput } from "@/components/ui/DateInput";
import { stopAtUnreadDate } from "@/components/ui/unread-date";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Form } from "@/components/ui/Form";
import { RadioGroup, Textarea, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { NO_CONTACT } from "@/types/hr";
import type { EmployeeContact, EmployeeRow } from "@/types/hr";
import { saveEmployeeAction } from "../actions";
import { NO_HR_ERRORS, hrErrorsOf } from "./hr-errors";
import type { HrErrors } from "./hr-errors";
import { carryBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

type Opt = { value: string; label: string };
const NEW_DEPT = "__new__";

/**
 * An employee's card (PRD 06 §2, T005 Task 12): name, phone (the payslip goes to it on WhatsApp), branch, department (a new one is typed),
 * job, the member he is (a cashier is an employee too: H2), how he is paid and his bank account (shown to hr.employees.manage only, carry 3),
 * the hire date and, to end his service, the last day. Saved by employee_upsert with every field of the form (an edit sends them all; the
 * RPC keeps what is unchanged). A lost answer is said: a new employee may have been saved, so the list is checked before trying again.
 */
function EmployeeFormBody({ companyId, employee, branches, defaultBranchId = null, departments, members, canManage, back, today, contact }: {
  companyId: string; branches: Opt[]; departments: Opt[]; members: Opt[]; canManage: boolean; back?: string | null; today: string;
  /** T009: his contact data as the member reads them; null = this member does not (a branch manager): no field, nothing sent */
  contact: EmployeeContact | null;
} & (
  // R42: the branch a NEW employee starts in (his pay is booked there); a saved one keeps his own
  { employee: null; defaultBranchId: string | null } | { employee: EmployeeRow; defaultBranchId?: undefined }
)) {
  const created = useFormCreated();
  const t = useTranslations("hr.employee");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const router = useRouter();
  const notify = useNotify();
  const busy = useRef(false);
  const e = employee;
  const [name, setName] = useState(e?.fullName ?? "");
  const [phone, setPhone] = useState(e?.phone ?? "");
  const [pickedBranch, setBranchId] = useState<string | null>(e?.branchId ?? null);
  const branchId = pickedBranch ?? defaultBranchId ?? "";
  const [dept, setDept] = useState(e?.departmentId ?? "");
  const [deptName, setDeptName] = useState("");
  const [job, setJob] = useState(e?.jobTitle ?? "");
  const [memberId, setMemberId] = useState(e?.memberId ?? "");
  const [pay, setPay] = useState<"cash" | "bank">(e?.payMethod ?? "cash");
  const [bank, setBank] = useState(e?.bankAccount ?? "");
  const [hired, setHired] = useState(e?.hiredOn ?? today);
  const [notes, setNotes] = useState(e?.notes ?? "");
  const [reach, setReach] = useState(contact ?? NO_CONTACT);
  const [ending, setEnding] = useState(false);
  /** the end was pressed while the hire date behind the dialog is empty or cannot be read */
  const [noHire, setNoHire] = useErrorState(false);
  const [endOn, setEndOn] = useState(today);
  const once = useCreateOnce();
  const [errors, setErrors] = useErrorState<HrErrors>(NO_HR_ERRORS);
  const [pending, setPending] = useState(false);
  const [dirty, setDirty] = useState(false);
  const edit = <T,>(set: (v: T) => void) => (v: T) => { set(v); setDirty(true); setErrors(NO_HR_ERRORS); };

  async function save(extra: { endedOn?: string | null } = {}) {
    if (busy.current) return;
    if (!name.trim()) return setErrors({ ...NO_HR_ERRORS, fields: { full_name: t("nameRequired") } });
    if (dept === NEW_DEPT && !deptName.trim()) return setErrors({ ...NO_HR_ERRORS, fields: { department_name: t("deptRequired") } });
    const body = {
      ...(e ? { id: e.id } : {}),
      fullName: name.trim(), phone: phone.trim() || null, branchId, jobTitle: job.trim() || null, memberId: memberId || null, payMethod: pay,
      hiredOn: hired, notes: notes.trim() || null,
      ...(dept === NEW_DEPT ? { departmentName: deptName.trim() } : { departmentId: dept || null }),
      ...(canManage ? { bankAccount: pay === "bank" ? bank.trim() || null : null } : {}),
      ...(canManage && contact ? { contact: Object.fromEntries(Object.entries(reach).map(([k, v]) => [k, v?.trim() || null])) } : {}),
      ...extra,
    };
    busy.current = true;
    setPending(true);
    let stale = false;
    const res = await saveEmployeeAction(e ? { companyId, ...body } : once.send({ companyId, ...body })).catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    busy.current = false;
    setPending(false);
    setEnding(false);
    const named = !e && once.refused(res);
    if (res?.ok) {
      setDirty(false);
      // a new employee saved: the next «أضف موظفاً» opens empty (FreshForm; Next keeps the visited page alive but hidden)
      if (!e) created();
      const id = String((res.data as { id?: unknown } | null)?.id ?? e?.id ?? "");
      notify.saved(t("saved"), replayed(res), { id, label: name.trim(), href: carryBranch(`/${companyId}/hr/employees/${id}`, window.location.search) });
      if (back) { router.push(back); return; }
      router.push(carryBranch(`/${companyId}/hr/employees/${id}`, window.location.search));
      router.refresh();
      return;
    }
    if (named) return;
    setErrors(res ? hrErrorsOf(th, te, res, ["full_name", "phone", "branch_id", "department_name", "member_id", "hired_on", "ended_on", "bank_account_display", "code",
      "email", "address", "emergency_contact.name", "emergency_contact.relation", "emergency_contact.phone"])
      : { ...NO_HR_ERRORS, form: stale ? te("staleVersion") : t("lost") });
  }
  function submit(ev: FormEvent<HTMLFormElement>) { ev.preventDefault(); void save(); }

  const ended = e?.status === "ended";
  const reachField = (key: keyof EmployeeContact, field: string, maxLength: number, more: { hint?: string; inputMode?: "email" | "tel" } = {}) => (
    <TextInput label={t(`contact.${key}`)} value={reach[key] ?? ""} onChange={(x) => edit(setReach)({ ...reach, [key]: x.target.value })} maxLength={maxLength} autoComplete="off"
      dir={more.inputMode ? "ltr" : undefined} error={errors.fields[field]} disabled={!canManage} data-testid={`employee-${key}`} {...more} />
  );
  return (
    <Card>
      <Form onSubmit={submit}>
        <LeaveGuard when={dirty && !pending} messages={ui.leave} />
        <RecordedBefore answer={once.earlierOf()} open={(id) => `/${companyId}/hr/employees/${id}`} />
        <ErrorAlert error={errors.form} refusal={errors.refusal} testId="hr-error" />
        {ended ? <Alert tone="info">{t("endedNotice", { date: e!.endedOn ?? "" })}</Alert> : null}
        <TextInput label={t("name")} value={name} onChange={(x) => edit(setName)(x.target.value)} maxLength={200} autoComplete="off" required error={errors.fields.full_name}
          disabled={!canManage} data-testid="employee-name" />
        <TextInput label={t("phone")} hint={t("phoneHint")} dir="ltr" inputMode="tel" value={phone} onChange={(x) => edit(setPhone)(x.target.value)} maxLength={30}
          autoComplete="off" error={errors.fields.phone} disabled={!canManage} data-testid="employee-phone" />
        <SearchSelect label={t("branch")} options={branches} messages={ui.select} value={branchId} onChange={edit(setBranchId)} error={errors.fields.branch_id} disabled={!canManage} />
        <SearchSelect label={t("department")} options={[...departments, ...(canManage ? [{ value: NEW_DEPT, label: t("newDepartment") }] : [])]} messages={ui.select}
          value={dept} onChange={edit(setDept)} clearable placeholder={t("noDepartment")} disabled={!canManage} />
        {dept === NEW_DEPT ? <TextInput label={t("departmentName")} value={deptName} onChange={(x) => edit(setDeptName)(x.target.value)} maxLength={120} error={errors.fields.department_name} /> : null}
        <TextInput label={t("job")} value={job} onChange={(x) => edit(setJob)(x.target.value)} maxLength={120} disabled={!canManage} />
        <SearchSelect label={t("member")} hint={t("memberHint")} options={members} messages={ui.select} value={memberId} onChange={edit(setMemberId)} clearable
          placeholder={t("noMember")} error={errors.fields.member_id} disabled={!canManage} />
        <RadioGroup legend={t("payMethod")} name="pay-method" value={pay} onChange={(v) => edit(setPay)(v as "cash" | "bank")} disabled={!canManage}
          options={[{ value: "cash", label: t("payCash") }, { value: "bank", label: t("payBank") }]} />
        {canManage && pay === "bank" ? (
          <TextInput label={t("bankAccount")} hint={t("bankHint")} dir="ltr" value={bank} onChange={(x) => edit(setBank)(x.target.value)} maxLength={60} autoComplete="off"
            error={errors.fields.bank_account_display} />
        ) : null}
        <DateInput label={t("hiredOn")} value={hired} onChange={edit(setHired)} messages={ui.date} required error={errors.fields.hired_on} disabled={!canManage} />
        {contact ? (
          <>
            <Heading>{t("contact.title")}</Heading>
            <Text variant="meta">{t("contact.who")}</Text>
            {reachField("email", "email", 254, { inputMode: "email" })}
            {reachField("address", "address", 500)}
            {reachField("emergencyName", "emergency_contact.name", 200, { hint: t("contact.emergencyHint") })}
            {reachField("emergencyRelation", "emergency_contact.relation", 60)}
            {reachField("emergencyPhone", "emergency_contact.phone", 30, { inputMode: "tel" })}
          </>
        ) : null}
        <Textarea label={t("notes")} value={notes} onChange={(x) => edit(setNotes)(x.target.value)} maxLength={1000} disabled={!canManage} />
        {canManage ? (
          <Actions>
            <Button variant="primary" type="submit" pending={pending} pendingLabel={t("saving")} data-testid="employee-save">{t("save")}</Button>
            {e && !ended ? <Button variant="danger" type="button" disabled={pending} onClick={() => setEnding(true)}>{t("end")}</Button> : null}
            {e && ended ? <Button type="button" disabled={pending} onClick={() => { if (!stopAtUnreadDate()) void save({ endedOn: null }); }}>{t("reactivate")}</Button> : null}
          </Actions>
        ) : <Text variant="meta">{t("readOnly")}</Text>}
        <FieldError>{errors.fields.ended_on}</FieldError>
      </Form>
      <ConfirmDialog open={ending} tone="warning" title={t("endTitle")} onClose={() => { setEnding(false); setNoHire(false); }}
        onConfirm={() => { if (!hired) setNoHire(true); else if (!stopAtUnreadDate()) void save({ endedOn: endOn }); }}
        confirmLabel={t("end")} cancelLabel={c("cancel")} pending={pending}>
        <Stack>
          <Text>{t("endDetail")}</Text>
          {/* the field is on the page behind, which the dialog covers */}
          <ErrorAlert error={noHire ? t("endNoHire") : null} />
          <DateInput label={t("endedOn")} value={endOn} onChange={setEndOn} messages={ui.date} required />
        </Stack>
      </ConfirmDialog>
    </Card>
  );
}

/** EmployeeForm that opens empty on the next visit after a successful create (FreshForm, final fix wave 2). */
export function EmployeeForm(props: Parameters<typeof EmployeeFormBody>[0]) {
  return <FreshForm><EmployeeFormBody {...props} /></FreshForm>;
}
