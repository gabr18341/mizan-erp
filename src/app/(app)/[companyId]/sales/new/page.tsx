import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { SaleForm } from "@/features/sales/components/SaleForm";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function NewSalePage({ params }: PageProps<"/[companyId]/sales/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewSale params={params} />
    </Suspense>
  );
}

async function NewSale({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.salesCreate) return <NoPermission />;
  const [warehouses, customers, boxes] = await Promise.all([
    salesService.warehouses(companyId), salesService.customers(companyId), salesService.cashBoxes(companyId),
  ]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("sale.title")} />
      <SaleForm companyId={companyId} warehouses={warehouses} customers={customers} boxes={boxes} />
    </Stack>
  );
}
