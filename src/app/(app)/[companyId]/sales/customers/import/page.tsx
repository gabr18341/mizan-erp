import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PartyImport } from "@/features/purchases/components/PartyImport";
import { getShell } from "../../../shell-data";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function ImportCustomersPage({ params, searchParams }: PageProps<"/[companyId]/sales/customers/import">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <ImportCustomers params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** The customers import (PRD 01 §10; T005 Task 2 RPCs, carry 2): the same screen as the suppliers', for sales.customers.manage. */
async function ImportCustomers({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.customersManage) return <NoPermission />;
  const t = await getTranslations("purchases.import");
  return (
    <Stack gap="lg">
      <PageHeader title={t("title.customers")} />
      <PartyImport companyId={companyId} kind="customers" listHref={hrefWithBranch(`/${companyId}/sales/customers`, currentBranchId(sp, shell.branches))} />
    </Stack>
  );
}
