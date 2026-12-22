"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FormDialog } from "@/components/ui/dialogs";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { Checkbox, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import type { Department, HrSettings, LeaveType, PayComponent } from "@/types/hr";
import { saveDepartmentAction, saveHrSettingsAction, saveLeaveTypeAction, savePayComponentAction } from "../actions";
import { amountText, typed, wholeNumber } from "../hr-model";
import { NO_HR_ERRORS, hrErrorsOf } from "./hr-errors";
import type { HrErrors } from "./hr-errors";

type Dialog =
  | { kind: "leave"; id?: string; name: string; days: string; paid: boolean; active: boolean }
  | { kind: "dept"; id?: string; name: string; active: boolean }
  | { kind: "component"; id: string; name: string; rate: string; percent: boolean; active: boolean };

/**
 * «إعدادات الموارد البشرية» (carry 1, owner decision): the values the payroll reads (the absence divisor, the overtime rate, the late rule),
 * the leave types (annual days, paid or not), the departments and the pay components' rates. The template values stay until changed. A
 * change applies to new runs and to the recalculation of drafts; an approved run keeps its stored lines (said on the screen). Values that
 * change pay need hr.payroll.view as well (the server decides; the fields say who can).
 */
export function HrSettingsForm({ companyId, settings, leaveTypes, departments, components, canPay }: {
  companyId: string; settings: HrSettings | null; leaveTypes: LeaveType[]; departments: Department[]; components: PayComponent[] | null; canPay: boolean;
}) {
  const t = useTranslations("hr.settings");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const router = useRouter();
  const busy = useRef(false);
  const [divisor, setDivisor] = useState(String(settings?.absenceDivisor ?? 30));
  const [overtime, setOvertime] = useState(String(settings?.overtimeRate ?? 1.5));
  const [grace, setGrace] = useState(String(settings?.lateRule.graceMinutes ?? 0));
  const [unit, setUnit] = useState<"minute" | "hour">(settings?.lateRule.unit ?? "minute");
  const once = useCreateOnce();
  /** the leave type or department just added was recorded by an earlier press */
  const [again, setAgain] = useState(false);
  const [errors, setErrors] = useState<HrErrors>(NO_HR_ERRORS);
  const [saved, setSaved] = useState(false);
  const [pending, setPending] = useState<string | null>(null);
  const [dialog, setDialog] = useState<Dialog | null>(null);
  const [dialogError, setDialogError] = useState<{ text: string | null; refusal?: ActionResult<unknown> }>({ text: null });

  async function saveValues(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    setSaved(false);
    const d = wholeNumber(divisor, 31);
    const g = wholeNumber(grace, 240);
    const o = amountText(overtime, 3);
    const fields: Record<string, string> = {};
    if (d === null || d < 1) fields.absence_divisor = t("invalid.divisor");
    if (o === null || Number(o) > 10) fields.overtime_rate = t("invalid.overtime");
    if (g === null) fields["late_rule.grace_minutes"] = t("invalid.grace");
    if (Object.keys(fields).length) return setErrors({ ...NO_HR_ERRORS, fields });
    busy.current = true;
    setPending("values");
    const res = await saveHrSettingsAction({ companyId, absenceDivisor: d!, overtimeRate: o!, graceMinutes: g!, unit }).catch(() => undefined);
    busy.current = false;
    setPending(null);
    if (res?.ok) { setErrors(NO_HR_ERRORS); setSaved(true); router.refresh(); return; }
    setErrors(res ? hrErrorsOf(th, te, res, ["absence_divisor", "overtime_rate", "late_rule.grace_minutes", "late_rule.unit"]) : { ...NO_HR_ERRORS, form: te("network") });
  }

  async function saveDialog(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!dialog || busy.current) return;
    setDialogError({ text: null });
    let call: () => Promise<ActionResult<unknown> | undefined>;
    if (dialog.kind === "leave") {
      const days = dialog.days.trim() === "" ? null : wholeNumber(dialog.days, 366);
      if (!dialog.name.trim()) return setDialogError({ text: t("invalid.name") });
      if (dialog.days.trim() !== "" && days === null) return setDialogError({ text: t("invalid.days") });
      const input = { companyId, ...(dialog.id ? { id: dialog.id } : {}), nameAr: dialog.name.trim(), annualDays: days, isActive: dialog.active,
        ...(canPay ? { paid: dialog.paid } : {}) };
      call = () => saveLeaveTypeAction(dialog.id ? input : once.send(input, dialog.kind));
    } else if (dialog.kind === "dept") {
      if (!dialog.name.trim()) return setDialogError({ text: t("invalid.name") });
      const input = { companyId, ...(dialog.id ? { id: dialog.id } : {}), nameAr: dialog.name.trim(), isActive: dialog.active };
      call = () => saveDepartmentAction(dialog.id ? input : once.send(input, dialog.kind));
    } else {
      const r = amountText(dialog.rate, 4);
      if (r === null || (dialog.percent && Number(r) > 100)) return setDialogError({ text: t("invalid.rate") });
      call = () => savePayComponentAction({ companyId, id: dialog.id, rate: typed(dialog.rate), isActive: dialog.active });
    }
    busy.current = true;
    setPending("dialog");
    const res = await call().catch(() => undefined);
    busy.current = false;
    setPending(null);
    const named = !dialog.id && once.refused(res, dialog.kind);
    if (named || res?.ok || !res) router.refresh();
    if (named) return;
    if (res?.ok) { setAgain(replayed(res)); setDialog(null); return; }
    setDialogError(res ? { text: hrErrorsOf(th, te, res).form, refusal: res } : { text: te("network") });
  }
  const open = (d: Dialog) => { setAgain(false); setDialogError({ text: null }); setDialog(d); };

  return (
    <Stack gap="lg">
      {again ? <Alert tone="success">{te("recorded.before")}</Alert> : null}
      <Alert tone="info">{t("appliesTo")}</Alert>
      <Card>
        <Form onSubmit={saveValues}>
          <Heading>{t("values")}</Heading>
          {saved ? <Alert tone="success"><span data-testid="settings-saved">{t("saved")}</span></Alert> : null}
          {errors.form ? <Alert tone="error" action={<FixLink refusal={errors.refusal} />}><span data-testid="hr-error">{errors.form}</span></Alert> : null}
          <TextInput label={t("divisor")} hint={t("divisorHint")} inputMode="numeric" dir="ltr" value={divisor} onChange={(e) => setDivisor(e.target.value)}
            error={errors.fields.absence_divisor} disabled={!canPay} data-testid="settings-divisor" />
          <TextInput label={t("overtime")} hint={t("overtimeHint")} inputMode="decimal" dir="ltr" value={overtime} onChange={(e) => setOvertime(e.target.value)}
            error={errors.fields.overtime_rate} disabled={!canPay} data-testid="settings-overtime" />
          <TextInput label={t("grace")} hint={t("graceHint")} inputMode="numeric" dir="ltr" value={grace} onChange={(e) => setGrace(e.target.value)}
            error={errors.fields["late_rule.grace_minutes"]} disabled={!canPay} />
          <Select label={t("unit")} value={unit} onChange={(e) => setUnit(e.target.value as "minute" | "hour")} disabled={!canPay} error={errors.fields["late_rule.unit"]}
            options={[{ value: "minute", label: t("unitMinute") }, { value: "hour", label: t("unitHour") }]} />
          {canPay ? <Actions><Button variant="primary" type="submit" pending={pending === "values"} data-testid="settings-save">{t("save")}</Button></Actions>
            : <Text variant="meta">{t("payWho")}</Text>}
        </Form>
      </Card>

      <Card>
        <Stack>
          <Heading>{t("leaveTypes")}</Heading>
          <DataTable label={t("leaveTypes")} rows={leaveTypes} rowKey={(l) => l.id} rowAttrs={(l) => ({ "data-testid": `leave-${l.code}` })}
            rowState={(l) => (l.isActive ? undefined : "inactive")} columns={[
              { key: "name", header: t("name"), kind: "name", cell: (l) => <bdi>{l.nameAr}</bdi> },
              { key: "days", header: t("annualDays"), kind: "num", cell: (l) => (l.annualDays === null ? t("noBalance") : <bdi dir="ltr">{l.annualDays}</bdi>) },
              { key: "paid", header: t("paid"), cell: (l) => (l.paid ? t("paidYes") : t("paidNo")) },
              { key: "state", header: t("state"), cell: (l) => <StatusBadge tone={l.isActive ? "posted" : "neutral"}>{l.isActive ? t("active") : t("stopped")}</StatusBadge> },
              { key: "act", header: t("actions"), kind: "actions", cell: (l) => <Button onClick={() => open({ kind: "leave", id: l.id, name: l.nameAr, days: l.annualDays === null ? "" : String(l.annualDays), paid: l.paid, active: l.isActive })}
                data-testid={`leave-edit-${l.code}`}>{c("edit")}</Button> },
            ]} />
          <Actions><Button icon="plus" onClick={() => open({ kind: "leave", name: "", days: "", paid: true, active: true })}>{t("addLeave")}</Button></Actions>
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>{t("departments")}</Heading>
          {departments.length === 0 ? <Text variant="meta">{t("noDepartments")}</Text> : (
            <DataTable label={t("departments")} rows={departments} rowKey={(d) => d.id} rowState={(d) => (d.isActive ? undefined : "inactive")} columns={[
              { key: "name", header: t("name"), kind: "name", cell: (d) => <bdi>{d.nameAr}</bdi> },
              { key: "state", header: t("state"), cell: (d) => <StatusBadge tone={d.isActive ? "posted" : "neutral"}>{d.isActive ? t("active") : t("stopped")}</StatusBadge> },
              { key: "act", header: t("actions"), kind: "actions", cell: (d) => <Button onClick={() => open({ kind: "dept", id: d.id, name: d.nameAr, active: d.isActive })}>{c("edit")}</Button> },
            ]} />
          )}
          <Actions><Button icon="plus" onClick={() => open({ kind: "dept", name: "", active: true })}>{t("addDepartment")}</Button></Actions>
        </Stack>
      </Card>

      {components ? (
        <Card>
          <Stack>
            <Heading>{t("components")}</Heading>
            <Text variant="meta">{t("componentsNote")}</Text>
            <DataTable label={t("components")} rows={components} rowKey={(x) => x.id} rowState={(x) => (x.isActive ? undefined : "inactive")} columns={[
              { key: "name", header: t("name"), kind: "name", cell: (x) => <bdi>{x.nameAr}</bdi> },
              { key: "kind", header: t("kind"), cell: (x) => t(`kindName.${x.kind}`) },
              { key: "rate", header: t("rate"), kind: "num", cell: (x) => <bdi dir="ltr">{x.rate}{x.calc === "percent_of_basic" ? "%" : ""}</bdi> },
              { key: "act", header: t("actions"), kind: "actions", cell: (x) => <Button onClick={() => open({ kind: "component", id: x.id, name: x.nameAr, rate: String(x.rate),
                percent: x.calc === "percent_of_basic", active: x.isActive })}>{c("edit")}</Button> },
            ]} />
          </Stack>
        </Card>
      ) : null}

      <FormDialog open={dialog !== null} title={dialog?.kind === "leave" ? t("leaveTitle") : dialog?.kind === "dept" ? t("deptTitle") : t("componentTitle")}
        onClose={() => setDialog(null)} onSubmit={(e) => void saveDialog(e)} pending={pending === "dialog"} error={dialogError.text} refusal={dialogError.refusal}
        submitLabel={c("save")} cancelLabel={c("cancel")}>
        {dialog && !dialog.id ? <RecordedBefore answer={once.earlierOf(dialog.kind)} /> : null}
        {dialog && dialog.kind !== "component" ? (
          <TextInput label={t("name")} value={dialog.name} maxLength={120} onChange={(e) => setDialog({ ...dialog, name: e.target.value })} data-testid="dialog-name" />
        ) : null}
        {dialog?.kind === "leave" ? (
          <>
            <TextInput label={t("annualDays")} hint={t("annualDaysHint")} inputMode="numeric" dir="ltr" value={dialog.days} onChange={(e) => setDialog({ ...dialog, days: e.target.value })}
              data-testid="dialog-days" />
            <Checkbox label={t("paidLabel")} checked={dialog.paid} disabled={!canPay} onChange={(e) => setDialog({ ...dialog, paid: e.target.checked })} />
            {!canPay ? <Text variant="meta">{t("paidWho")}</Text> : null}
          </>
        ) : null}
        {dialog?.kind === "component" ? (
          <TextInput label={dialog.percent ? t("ratePercent") : t("rateAmount")} hint={dialog.name} inputMode="decimal" dir="ltr" value={dialog.rate}
            onChange={(e) => setDialog({ ...dialog, rate: e.target.value })} />
        ) : null}
        {dialog ? <Checkbox label={t("activeLabel")} checked={dialog.active} onChange={(e) => setDialog({ ...dialog, active: e.target.checked })} /> : null}
      </FormDialog>
    </Stack>
  );
}
