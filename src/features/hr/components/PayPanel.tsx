"use client";

import { recordedIn } from "@/lib/actions/recorded-read";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { FormDialog } from "@/components/ui/dialogs";
import { Select, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { day, money } from "@/features/sales/components/format";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { EmployeeComponent, PayComponent, SalaryRow } from "@/types/hr";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { setComponentAction, setSalaryAction } from "../actions";
import { amountText, badNumber, typed } from "../hr-model";
import { hrMessage } from "./hr-errors";

/**
 * An employee's pay (hr.payroll.view only: the page renders this panel for no one else, and RLS returns no row of it either): the basic
 * salary with its history (a new amount from a date; a USD salary is paid in pounds at the approval day's rate, q4), and the pay components
 * he has (housing, transport, insurance, tax...) with their rate for him. Writing needs hr.employees.manage too (the RPCs decide).
 */
export function PayPanel({ companyId, employeeId, salaries, components, catalog, canWrite, hiredOn, today }: {
  companyId: string; employeeId: string; salaries: SalaryRow[]; components: EmployeeComponent[]; catalog: PayComponent[]; canWrite: boolean;
  hiredOn: string; today: string;
}) {
  const t = useTranslations("hr.pay");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const notify = useNotify();
  const c = useTranslations("common");
  const ui = useUiMessages();
  const router = useRouter();
  const busy = useRef(false);
  const once = useCreateOnce();
  const [dialog, setDialog] = useState<"salary" | "component" | null>(null);
  const [from, setFrom] = useState(salaries.length ? today : hiredOn);
  const [basic, setBasic] = useState("");
  const [currency, setCurrency] = useState<"SDG" | "USD">(salaries[0]?.currency ?? "SDG");
  const [componentId, setComponentId] = useState(catalog.find((x) => x.isActive)?.id ?? "");
  const [rate, setRate] = useState("");
  const [error, setError] = useErrorState<string | null>(null);
  const [pending, setPending] = useState(false);
  const byId = new Map(catalog.map((x) => [x.id, x]));
  const current = salaries[0] ?? null;

  const scope = dialog ?? "";
  const named = recordedIn(once.earlierOf(scope) ?? undefined);

  async function submit() {
    if (busy.current) return;
    setError(null);
    if (dialog === "salary" && amountText(basic) === null) return setError(t("basicInvalid"));
    if (dialog === "component" && badNumber(rate)) return setError(t("rateInvalid"));
    busy.current = true;
    setPending(true);
    const res = dialog === "salary"
      ? await setSalaryAction(once.send({ companyId, employeeId, effectiveFrom: from, basic: typed(basic), currency }, scope)).catch(() => undefined)
      : await setComponentAction(once.send({ companyId, employeeId, componentId, effectiveFrom: from, ...(rate.trim() ? { rate: typed(rate) } : {}) }, scope)).catch(() => undefined);
    busy.current = false;
    setPending(false);
    const named = once.refused(res, scope);
    if (named || res?.ok || !res) router.refresh();
    if (named) return;
    if (res?.ok) { notify.saved(t(dialog === "salary" ? "salarySaved" : "componentSaved"), replayed(res), byName(dialog === "salary" ? t("salaryTitle") : byId.get(componentId)?.nameAr ?? "")); setDialog(null); setBasic(""); setRate(""); return; }
    setError(res ? hrMessage(th, te, res) : te("network"));
  }
  const unit = (p: PayComponent | undefined) => (p?.calc === "percent_of_basic" ? "%" : "");

  return (
    <Card>
      <Stack>
        <Heading>{t("title")}</Heading>
        {current ? (
          <Text testId="salary-current">{t("current", { amount: money(current.basic, current.currency), date: day(current.effectiveFrom) })}</Text>
        ) : <Alert tone="warning">{t("noSalary")}</Alert>}
        {salaries.length > 1 ? (
          <DataTable label={t("history")} rows={salaries} rowKey={(s) => s.id} columns={[
            { key: "from", header: t("from"), cell: (s) => <bdi dir="ltr">{day(s.effectiveFrom)}</bdi> },
            { key: "basic", header: t("basic"), kind: "num", cell: (s) => <bdi dir="ltr">{money(s.basic, s.currency)}</bdi> },
          ]} />
        ) : null}
        <Heading>{t("components")}</Heading>
        {components.length === 0 ? <Text variant="meta">{t("noComponents")}</Text> : (
          <DataTable label={t("components")} rows={components} rowKey={(x) => x.id} columns={[
            { key: "name", header: t("component"), kind: "name", cell: (x) => <bdi>{byId.get(x.componentId)?.nameAr ?? "—"}</bdi> },
            { key: "kind", header: t("kind"), cell: (x) => t(`kindName.${byId.get(x.componentId)?.kind ?? "allowance"}`) },
            { key: "rate", header: t("rate"), kind: "num", cell: (x) => <bdi dir="ltr">{x.rate === null ? t("defaultRate", { rate: byId.get(x.componentId)?.rate ?? 0 }) : `${x.rate}${unit(byId.get(x.componentId))}`}</bdi> },
            { key: "from", header: t("from"), cell: (x) => <bdi dir="ltr">{day(x.effectiveFrom)}{x.effectiveTo ? ` – ${day(x.effectiveTo)}` : ""}</bdi> },
          ]} />
        )}
        {canWrite ? (
          <Actions>
            <Button onClick={() => { setError(null); setDialog("salary"); }} data-testid="salary-set">{current ? t("change") : t("set")}</Button>
            {catalog.some((x) => x.isActive) ? <Button onClick={() => { setError(null); setDialog("component"); }}>{t("addComponent")}</Button> : null}
          </Actions>
        ) : null}
      </Stack>
      <FormDialog open={dialog !== null} title={dialog === "salary" ? t("salaryTitle") : t("componentTitle")} onClose={() => setDialog(null)} onSubmit={(ev) => { ev.preventDefault(); void submit(); }}
        pending={pending} error={error} submitLabel={c("save")} cancelLabel={c("cancel")}>
        <RecordedBefore answer={once.earlierOf(scope)} about={named?.of ? byId.get(named.of)?.nameAr : undefined} />
        <DateInput label={t("from")} value={from} onChange={setFrom} messages={ui.date} required min={hiredOn} hint={t("fromHint")} />
        {dialog === "salary" ? (
          <>
            <TextInput label={t("basic")} inputMode="decimal" dir="ltr" autoComplete="off" value={basic} onChange={(e) => setBasic(e.target.value)} data-testid="salary-basic" />
            <Select label={t("currency")} value={currency} onChange={(e) => setCurrency(e.target.value as "SDG" | "USD")}
              options={[{ value: "SDG", label: t("sdg") }, { value: "USD", label: t("usd") }]} />
            {currency === "USD" ? <Text variant="meta">{t("usdNote")}</Text> : null}
          </>
        ) : (
          <>
            <Select label={t("component")} value={componentId} onChange={(e) => setComponentId(e.target.value)}
              options={catalog.filter((x) => x.isActive).map((x) => ({ value: x.id, label: `${x.nameAr} (${t(`kindName.${x.kind}`)})` }))} />
            <TextInput label={byId.get(componentId)?.calc === "percent_of_basic" ? t("ratePercent") : t("rateAmount")} hint={t("rateHint", { rate: byId.get(componentId)?.rate ?? 0 })}
              inputMode="decimal" dir="ltr" autoComplete="off" value={rate} onChange={(e) => setRate(e.target.value)} />
          </>
        )}
      </FormDialog>
    </Card>
  );
}
