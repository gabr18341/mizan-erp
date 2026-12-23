import { todayIso } from "@/lib/date/dates";
import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { DataTable } from "@/components/ui/DataTable";
import { Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { PageHeader } from "@/components/ui/text";
import { RunCreate } from "@/features/hr/components/RunCreate";
import { hrService } from "@/features/hr/service";
import { hrShell } from "../hr-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

const tone = (s: string) => (s === "paid" ? "posted" : s === "approved" ? "posted" : s === "draft" ? "draft" : "cancelled");

export default function PayrollPage({ params, searchParams }: PageProps<"/[companyId]/hr/payroll">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Payroll params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * «الرواتب» (PRD 06 §6): the runs of the latest months and «أنشئ مسير الشهر». hr.payroll.view only (q9): the branch manager has no entry in
 * the menu, and a direct link shows who can (carry 3).
 */
async function Payroll({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrPayrollView, "payroll");
  if (refusal || !shell) return refusal;
  const current = currentBranchId(sp, shell.branches);
  const [t, runs, zone] = await Promise.all([getTranslations("hr.payroll"), hrService.runs(companyId, { branchId: current }), hrService.companyZone(companyId)]);
  const month = todayIso(zone).slice(0, 7);
  const branch = new Map(shell.branches.map((b) => [b.id, b.nameAr]));
  const base = `/${companyId}/hr/payroll`;
  const scope = branchScope(shell, sp, base);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      {shell.can.hrPayrollPrepare ? <RunCreate companyId={companyId} month={month} branches={shell.branches.filter((b) => b.isActive).map((b) => ({ value: b.id, label: b.nameAr }))} /> : null}
      <BranchNote scope={scope} />
      {runs.length === 0 ? <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty> : (
        <DataTable label={t("title")} rows={runs} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `run-${r.number}` })} columns={[
          { key: "number", header: t("number"), rowHeader: true, cell: (r) => <Link href={hrefWithBranch(`${base}/${r.id}`, current)}><bdi dir="ltr">{r.number}</bdi></Link> },
          { key: "month", header: t("month"), cell: (r) => <bdi dir="ltr">{r.month.slice(0, 7)}</bdi> },
          { key: "branch", header: t("branch"), cell: (r) => (r.branchId ? <bdi>{branch.get(r.branchId) ?? "—"}</bdi> : t("allBranches")) },
          { key: "kind", header: t("kind"), cell: (r) => t(`kindName.${r.kind}`) },
          { key: "state", header: t("state"), cell: (r) => <StatusBadge tone={tone(r.status)}>{t(`status.${r.status}`)}</StatusBadge> },
        ]} />
      )}
    </Stack>
  );
}
