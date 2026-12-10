import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { DebtsList } from "@/features/sales/components/DebtsList";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function DebtsPage({ params }: PageProps<"/[companyId]/sales/debts">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Debts params={params} />
    </Suspense>
  );
}

async function Debts({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.customersView) return <NoPermission />;
  const [aging, customers] = await Promise.all([salesService.arAging(companyId), salesService.customers(companyId)]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("debts.title")} intro={`${t("debts.intro")} ${t("debts.agingNote")}`} />
      {aging ? (
        <DebtsList companyId={companyId} aging={aging} phones={new Map(customers.map((c) => [c.id, c]))} canCollect={shell.can.receiptPost}
          canManageCustomers={!!shell.can.customersManage} back={`/${companyId}/sales/debts`} />
      ) : <Alert tone="error">{t("reports.failed")}</Alert>}
    </Stack>
  );
}
