"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { Select } from "@/components/ui/inputs";
import { FilterBar } from "@/components/ui/layout";
import type { ActionResult } from "@/lib/actions/result";
import { createRunAction } from "../actions";
import { addMonths } from "../hr-model";
import { hrErrorsOf } from "./hr-errors";
import { carryBranch } from "@/lib/branch/current-branch";
import { recordedIn } from "@/lib/actions/recorded";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";

/**
 * «أنشئ مسير الشهر» (payroll_run_create): a month (this one or an earlier one) and a branch or all of them. A regular run of the month that
 * covers the same employees exists already (DUPLICATE {run_id}): the message opens it instead.
 */
export function RunCreate({ companyId, month, branches }: { companyId: string; month: string; branches: { value: string; label: string }[] }) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("hr.payroll");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const router = useRouter();
  const busy = useRef(false);
  const [m, setM] = useState(month);
  const [branch, setBranch] = useState("");
  const [pending, setPending] = useState(false);
  const once = useCreateOnce();
  const named = recordedIn(once.earlierOf() ?? undefined);
  const [error, setError] = useState<{ text: string; runId?: string; refusal?: ActionResult<unknown> } | null>(null);
  const months = Array.from({ length: 13 }, (_, k) => addMonths(month, -k));

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    busy.current = true;
    setPending(true);
    setError(null);
    const res = await createRunAction(once.send(m, { companyId, month: m, branchId: branch || null })).catch(() => undefined);
    busy.current = false;
    setPending(false);
    if (once.refused(res)) return;
    if (res?.ok) { router.push(carryBranch(`/${companyId}/hr/payroll/${String((res.data as { id?: unknown } | null)?.id ?? "")}`, window.location.search)); return; }
    if (!res) return setError({ text: te("network") });
    const runId = (res.detail as { run_id?: unknown } | undefined)?.run_id;
    setError({ text: hrErrorsOf(th, te, res).form ?? te("UNKNOWN"), runId: typeof runId === "string" ? runId : undefined, refusal: res });
  }

  return (
    <Card>
      <Form onSubmit={submit}>
        <RecordedBefore answer={once.earlierOf()} about={named ? `${(named.about ?? "").slice(0, 7)} — ${named.of ? branches.find((b) => b.value === named.of)?.label ?? "" : t("allBranches")}` : undefined} open={(id) => `/${companyId}/hr/payroll/${id}`} />
        {error ? (
          <Alert tone="error" action={error.runId ? <Button variant="ghost" href={keepBranch(`/${companyId}/hr/payroll/${error.runId}`)}>{t("openExisting")}</Button> : <FixLink refusal={error.refusal} />}>
            <span data-testid="hr-error">{error.text}</span>
          </Alert>
        ) : null}
        <FilterBar>
          <Select label={t("month")} value={m} onChange={(e) => setM(e.target.value)} options={months.map((x) => ({ value: x, label: x }))} />
          <Select label={t("branch")} value={branch} onChange={(e) => setBranch(e.target.value)} options={[{ value: "", label: t("allBranches") }, ...branches]} />
          <Button variant="primary" type="submit" pending={pending} pendingLabel={t("creating")} data-testid="run-create">{t("create")}</Button>
        </FilterBar>
      </Form>
    </Card>
  );
}
