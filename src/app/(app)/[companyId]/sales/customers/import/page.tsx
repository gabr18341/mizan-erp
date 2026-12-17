import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PartyImport } from "@/features/purchases/components/PartyImport";
import { getShell } from "../../../shell-data";

export default function ImportCustomersPage({ params }: PageProps<"/[companyId]/sales/customers/import">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <ImportCustomers params={params} />
    </Suspense>
  );
}

/** The customers import (PRD 01 §10; T005 Task 2 RPCs, carry 2): the same screen as the suppliers', for sales.customers.manage. */
async function ImportCustomers({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.customersManage) return <NoPermission />;
  const t = await getTranslations("purchases.import");
  return (
    <Stack gap="lg">
      <PageHeader title={t("title.customers")} />
      <PartyImport companyId={companyId} kind="customers" listHref={`/${companyId}/sales/customers`} />
    </Stack>
  );
}
