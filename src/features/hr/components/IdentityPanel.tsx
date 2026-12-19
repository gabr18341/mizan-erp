"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DateInput } from "@/components/ui/DateInput";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { Select, TextInput } from "@/components/ui/inputs";
import { Actions } from "@/components/ui/layout";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { Heading, Text } from "@/components/ui/text";
import { day } from "@/features/sales/components/format";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { EmployeeIdentity, Gender, IdentityType } from "@/types/hr";
import { saveIdentityAction } from "../actions";
import { GENDERS, ID_TYPES, identityChanges, identityExpired, identityForm, identityProblems, latestBirthDay } from "../identity-model";
import type { IdentityForm } from "../identity-model";
import { NO_HR_ERRORS, hrErrorsOf } from "./hr-errors";
import type { HrErrors } from "./hr-errors";

const FIELDS = ["id_type", "id_number", "id_expiry", "nationality", "date_of_birth", "gender", "social_insurance_no"] as const;

/**
 * «بيانات الهوية» of an employee's card (Mizan missing-fields plan, task M4): the document (national number, passport or residence permit)
 * with its number and expiry, the nationality, the date of birth, the gender and the social insurance number. The page renders this panel
 * only for hr.employees.manage (RLS gives nobody else the row, and only at the employee's branch). Saved by employee_identity_set with the
 * changed fields only (a field not sent stays; a cleared one is sent as null); the form checks the server's rules first, the server decides.
 */
export function IdentityPanel({ companyId, employeeId, identity, hiredOn, today }: {
  companyId: string; employeeId: string; identity: EmployeeIdentity | null; hiredOn: string; today: string;
}) {
  const t = useTranslations("hr.identity");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const router = useRouter();
  const busy = useRef(false);
  const stored = identityForm(identity);
  const [form, setForm] = useState<IdentityForm>(stored);
  const [errors, setErrors] = useState<HrErrors>(NO_HR_ERRORS);
  const [pending, setPending] = useState(false);
  const [note, setNote] = useState<"saved" | "unchanged" | null>(null);
  const changes = identityChanges(stored, form);
  const dirty = Object.keys(changes).length > 0;
  const set = <K extends keyof IdentityForm>(k: K) => (v: IdentityForm[K]) => { setForm((f) => ({ ...f, [k]: v })); setErrors(NO_HR_ERRORS); setNote(null); };

  async function submit(ev: FormEvent<HTMLFormElement>) {
    ev.preventDefault();
    if (busy.current) return;
    setNote(null);
    const problems = identityProblems(form, { today, hiredOn });
    if (problems.length) {
      return setErrors({ ...NO_HR_ERRORS, fields: Object.fromEntries(problems.map((p) => [p.field, th(`${p.field}.${p.code}`, { hired_on: day(hiredOn) })])) });
    }
    if (!dirty) return setNote("unchanged");
    busy.current = true;
    setPending(true);
    let stale = false;
    const res = await saveIdentityAction({ companyId, employeeId, ...changes })
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    busy.current = false;
    setPending(false);
    if (res?.ok) { setErrors(NO_HR_ERRORS); setNote("saved"); router.refresh(); return; }
    setErrors(res ? hrErrorsOf(th, te, res, FIELDS) : { ...NO_HR_ERRORS, form: stale ? te("staleVersion") : t("lost") });
  }

  const typeOptions = [{ value: "", label: t("noType") }, ...ID_TYPES.map((x) => ({ value: x, label: t(`type.${x}`) }))];
  const genderOptions = [{ value: "", label: t("noGender") }, ...GENDERS.map((x) => ({ value: x, label: t(`gender.${x}`) }))];
  return (
    <Card>
      <Form onSubmit={submit}>
        <LeaveGuard when={dirty && !pending} messages={ui.leave} />
        <Heading>{t("title")}</Heading>
        <Text variant="meta">{t("intro")}</Text>
        {errors.form ? <Alert tone="error" action={<FixLink refusal={errors.refusal} />}><span data-testid="identity-error">{errors.form}</span></Alert> : null}
        {note === "saved" ? <Alert tone="success">{t("saved")}</Alert> : null}
        {note === "unchanged" ? <Alert tone="info">{t("unchanged")}</Alert> : null}
        {identityExpired(stored, today) ? <Alert tone="warning">{t("expired", { date: day(stored.idExpiry) })}</Alert> : null}
        <Select label={t("idType")} value={form.idType} onChange={(e) => set("idType")(e.target.value as IdentityType | "")} options={typeOptions}
          error={errors.fields.id_type} data-testid="identity-type" />
        <TextInput label={t("idNumber")} hint={t("idNumberHint")} dir="ltr" autoComplete="off" maxLength={60} value={form.idNumber}
          onChange={(e) => set("idNumber")(e.target.value)} error={errors.fields.id_number} data-testid="identity-number" />
        <DateInput label={t("idExpiry")} value={form.idExpiry} onChange={set("idExpiry")} messages={ui.date} error={errors.fields.id_expiry} />
        <TextInput label={t("nationality")} hint={t("nationalityHint")} autoComplete="off" maxLength={60} value={form.nationality}
          onChange={(e) => set("nationality")(e.target.value)} error={errors.fields.nationality} />
        <DateInput label={t("dateOfBirth")} value={form.dateOfBirth} onChange={set("dateOfBirth")} messages={ui.date} max={latestBirthDay(today)} error={errors.fields.date_of_birth} />
        <Select label={t("genderLabel")} value={form.gender} onChange={(e) => set("gender")(e.target.value as Gender | "")} options={genderOptions}
          error={errors.fields.gender} />
        <TextInput label={t("socialInsuranceNo")} hint={t("socialInsuranceHint")} dir="ltr" autoComplete="off" maxLength={60} value={form.socialInsuranceNo}
          onChange={(e) => set("socialInsuranceNo")(e.target.value)} error={errors.fields.social_insurance_no} data-testid="identity-si" />
        <Actions>
          <Button variant="primary" type="submit" pending={pending} pendingLabel={t("saving")} data-testid="identity-save">{t("save")}</Button>
        </Actions>
      </Form>
    </Card>
  );
}
