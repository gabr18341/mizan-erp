import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { RangeFilter } from "@/features/sales/components/RangeFilter";
import { REPORT_TABS, SalesReports } from "@/features/sales/components/SalesReports";
import { salesService } from "@/features/sales/service";
import type { SummaryGroup } from "@/types/sales";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

const DAY = /^\d{4}-\d{2}-\d{2}$/;
const pick = (v: string | string[] | undefined) => (typeof v === "string" && DAY.test(v) ? v : undefined);

export default function SalesReportsPage({ params, searchParams }: PageProps<"/[companyId]/sales/reports">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="report" />}>
      <Reports params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Reports({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, shell] = await Promise.all([getTranslations("sales.reports"), getShell(companyId)]);
  if (!shell?.can.salesPost && !shell?.can.reports) return <NoPermission />;
  const profitAllowed = Boolean(shell.can.reports && shell.can.costView);
  const group = REPORT_TABS.find((g) => g === sp.group) ?? "day";
  const range = { from: pick(sp.from), to: pick(sp.to) };
  const [summary, profit] = await Promise.all([
    group === "profit" ? null : salesService.salesSummary(companyId, group as SummaryGroup, range),
    group === "profit" && profitAllowed ? salesService.itemProfitability(companyId, range) : null,
  ]);
  const base = `/${companyId}/sales/reports`;
  const query = `${range.from ? `&from=${range.from}` : ""}${range.to ? `&to=${range.to}` : ""}`;
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} />
      <RangeFilter action={base} from={range.from ?? ""} to={range.to ?? ""} keep={{ group }} labels={{ from: t("from"), to: t("to"), apply: t("apply") }} />
      <SalesReports base={base} active={group} query={query} profitAllowed={profitAllowed}
        summary={summary?.ok ? summary.data : null} profit={profit?.ok ? profit.data : null} />
    </Stack>
  );
}
