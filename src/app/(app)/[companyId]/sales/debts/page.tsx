import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { DebtsList } from "@/features/sales/components/DebtsList";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function DebtsPage({ params, searchParams }: PageProps<"/[companyId]/sales/debts">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Debts params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Debts({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, te, shell] = await Promise.all([getTranslations("sales"), getTranslations("exports"), getShell(companyId)]);
  if (!shell?.can.customersView) return <NoPermission />;
  const [aging, customers, templates] = await Promise.all([salesService.arAging(companyId), salesService.customers(companyId), salesService.whatsappTemplates(companyId)]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("debts.title")} intro={`${t("debts.intro")} ${t("debts.agingNote")}`}
        actions={aging ? <NoPrint><DownloadLink variant="button" href={`/api/sales/export/ar-aging?company=${companyId}`}>{te("download")}</DownloadLink></NoPrint> : undefined} />
      {aging ? (
        <DebtsList reminderTemplate={templates.reminder} companyId={companyId} aging={aging} phones={new Map(customers.map((c) => [c.id, c]))} canCollect={shell.can.receiptPost}
          canManageCustomers={!!shell.can.customersManage} canLink={shell.allBranches} branch={currentBranchId(sp, shell.branches)} back={hrefWithBranch(`/${companyId}/sales/debts`, currentBranchId(sp, shell.branches))} />
      ) : <Alert tone="error">{t("reports.failed")}</Alert>}
    </Stack>
  );
}
