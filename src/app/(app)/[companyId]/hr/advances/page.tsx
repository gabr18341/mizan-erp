import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Actions, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tabs } from "@/components/ui/Tabs";
import { PageHeader } from "@/components/ui/text";
import { day, money } from "@/features/sales/components/format";
import { hrService } from "@/features/hr/service";
import { hrShell } from "../hr-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

const STATUS = ["active", "settled", "cancelled"] as const;
const tone = (s: string) => (s === "active" ? "draft" : s === "settled" ? "posted" : "cancelled");

export default function AdvancesPage({ params, searchParams }: PageProps<"/[companyId]/hr/advances">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Advances params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * «السلف» (H6, carry 4/6): from report_advances, which never assumes a voucher (an overpayment a correction turned into an advance has
 * none: its source is the correction run). Active, settled or cancelled; what was deducted and what is left, the next month due.
 */
async function Advances({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!(c.hrView || c.hrAdvances || c.hrPayrollView), "advances");
  if (refusal || !shell) return refusal;
  const t = await getTranslations("hr.advances");
  const status = STATUS.find((s) => s === sp.status) ?? "active";
  const branch = currentBranchId(sp, shell.branches);
  const res = await hrService.advances(companyId, { status, branchId: branch });
  const rows = res.data?.rows ?? [];
  const base = `/${companyId}/hr/advances`;
  const scope = branchScope(shell, sp, base);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} actions={shell.can.hrAdvances ? (
        <Actions><Button variant="primary" icon="plus" href={hrefWithBranch(`${base}/new`, branch)} data-testid="advance-new">{t("new")}</Button></Actions>
      ) : undefined} />
      <BranchNote scope={scope} />
      <Tabs label={t("statusLabel")} active={status} items={STATUS.map((s) => ({ id: s, label: t(`status.${s}`), href: hrefWithBranch(`${base}?status=${s}`, branch) }))} />
      {!res.data ? <PageState tone="error">{t("failed")}</PageState> : rows.length === 0 ? <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty> : (
        <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `advance-${r.number}` })} columns={[
          { key: "number", header: t("number"), rowHeader: true, cell: (r) => <Link href={hrefWithBranch(`${base}/${r.id}`, branch)}><bdi dir="ltr">{r.number}</bdi></Link> },
          { key: "employee", header: t("employee"), kind: "name", cell: (r) => <bdi>{r.employee_name ?? "—"}</bdi> },
          { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.advance_date)}</bdi> },
          { key: "source", header: t("source"), cell: (r) => (r.source === "voucher" ? <bdi dir="ltr">{r.voucher_number ?? "—"}</bdi> : t("fromCorrection", { run: r.source_run_number ?? "—" })) },
          { key: "amount", header: t("amount"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.amount)}</bdi> },
          { key: "deducted", header: t("deducted"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.deducted)}</bdi> },
          { key: "remaining", header: t("remaining"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.remaining)}</bdi> },
          { key: "next", header: t("next"), cell: (r) => (r.next_month ? <bdi dir="ltr">{r.next_month.slice(0, 7)}</bdi> : "—") },
          { key: "state", header: t("state"), cell: (r) => <StatusBadge tone={tone(r.status)}>{t(`status.${r.status}`)}</StatusBadge> },
        ]} />
      )}
    </Stack>
  );
}
