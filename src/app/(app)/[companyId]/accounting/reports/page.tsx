import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import type { IconName } from "@/components/ui/Icon";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { REPORT_KINDS } from "@/types/accounting";
import type { ReportKind } from "@/types/accounting";

const ICON: Record<ReportKind, IconName> = {
  "trial-balance": "swap", "income-statement": "trend", "balance-sheet": "layers", "general-ledger": "book",
  "cash-movement": "cash", tax: "percent", fx: "bank", interbranch: "store",
};
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function ReportsPage({ params, searchParams }: PageProps<"/[companyId]/accounting/reports">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Reports params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Reports({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.reports) return <NoPermission />;
  const t = await getTranslations("accounting");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("reports.title")} />
      <NavCardGrid label={t("reports.title")}>
        {REPORT_KINDS.map((k) => (
          <NavCard key={k} href={hrefWithBranch(`/${companyId}/accounting/reports/${k}`, currentBranchId(sp, shell.branches))} icon={ICON[k]} title={t(`reports.kinds.${k}`)} />
        ))}
      </NavCardGrid>
    </Stack>
  );
}
