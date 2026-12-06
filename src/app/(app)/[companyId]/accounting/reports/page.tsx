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

export default function ReportsPage({ params }: PageProps<"/[companyId]/accounting/reports">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Reports params={params} />
    </Suspense>
  );
}

async function Reports({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.reports) return <NoPermission />;
  const t = await getTranslations("accounting");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("reports.title")} />
      <NavCardGrid label={t("reports.title")}>
        {REPORT_KINDS.map((k) => (
          <NavCard key={k} href={`/${companyId}/accounting/reports/${k}`} icon={ICON[k]} title={t(`reports.kinds.${k}`)} />
        ))}
      </NavCardGrid>
    </Stack>
  );
}
