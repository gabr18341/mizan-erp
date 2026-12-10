import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ReturnList } from "@/features/sales/components/SalesDocuments";
import { salesService } from "@/features/sales/service";
import { canReadReturns } from "@/lib/nav/sections";
import { getShell } from "../../shell-data";

/** «المرتجعات» (nav round N4 item 3): the posted returns, each opening its document. A return starts from its invoice. */
export default function ReturnsPage({ params }: PageProps<"/[companyId]/sales/returns">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Returns params={params} />
    </Suspense>
  );
}

async function Returns({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell || !canReadReturns(shell.can)) return <NoPermission />;
  const rows = await salesService.returns(companyId, { limit: 200 });
  const canStart = shell.can.returnPost && (shell.can.salesCreate || shell.can.salesPost);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("returns.title")} intro={t("returns.intro")}
        actions={canStart ? <Button variant="primary" icon="plus" href={`/${companyId}/sales/invoices`}>{t("returns.new")}</Button> : undefined} />
      <ReturnList companyId={companyId} rows={rows} canStart={canStart} />
    </Stack>
  );
}
