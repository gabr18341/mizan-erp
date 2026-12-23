import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { CustomerForm } from "@/features/sales/components/CustomerForm";
import { partiesService } from "@/features/parties/service";
import { salesService } from "@/features/sales/service";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { getShell } from "../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function NewCustomerPage({ params, searchParams }: PageProps<"/[companyId]/sales/customers/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewCustomer params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function NewCustomer({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, ts, shell] = await Promise.all([getTranslations("sales.customers"), getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.customersManage) return <NoPermission />;
  const [priceLists, defaultType, categories, cities] = await Promise.all([salesService.priceListOptions(companyId), salesService.customerTypeDefault(companyId),
    partiesService.categories(companyId, "customer"), salesService.customerCities(companyId)]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={t("newTitle")} />
      <CustomerForm companyId={companyId} customer={null} priceLists={priceLists} canManage memberAllBranches={shell.allBranches}
        branches={shell.branches.filter((b) => b.isActive).map((b) => ({ id: b.id, name: b.nameAr }))}
        back={safeReturnPath(sp[RETURN_PARAM], companyId)} focus={null} defaultType={defaultType} categories={categories} cities={cities} />
    </Stack>
  );
}
