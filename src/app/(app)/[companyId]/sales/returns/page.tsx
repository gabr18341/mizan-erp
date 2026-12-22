import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ReturnList } from "@/features/sales/components/SalesDocuments";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { salesService } from "@/features/sales/service";
import { canReadReturns } from "@/lib/nav/sections";
import { getShell } from "../../shell-data";

/** «المرتجعات» (nav round N4 item 3): the posted returns, each opening its document. A return starts from its invoice. */
export default function ReturnsPage({ params, searchParams }: PageProps<"/[companyId]/sales/returns">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Returns params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Returns({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell || !canReadReturns(shell.can)) return <NoPermission />;
  const rows = await salesService.returns(companyId, { limit: 200 });
  const branch = currentBranchId(sp, shell.branches);
  const canStart = shell.can.returnPost && (shell.can.salesCreate || shell.can.salesPost);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("returns.title")} intro={t("returns.intro")}
        actions={canStart ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/invoices`, branch)}>{t("returns.new")}</Button> : undefined} />
      <ReturnList companyId={companyId} rows={rows} canStart={canStart} branch={branch} />
    </Stack>
  );
}
