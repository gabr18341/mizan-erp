import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { CustomersList } from "@/features/sales/components/CustomersList";
import type { CustomerFilters } from "@/features/sales/components/CustomersList";
import { salesService } from "@/features/sales/service";
import { BRANCH_PARAM, currentBranchId } from "@/lib/branch/current-branch";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function CustomersPage({ params, searchParams }: PageProps<"/[companyId]/sales/customers">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Customers params={params} searchParams={searchParams} />
    </Suspense>
  );
}

const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);

async function Customers({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, ts, shell] = await Promise.all([getTranslations("sales.customers"), getTranslations("sales"), getShell(companyId)]);
  const canManage = !!shell?.can.customersManage;
  if (!shell || (!shell.can.customersView && !canManage)) return <NoPermission />;
  const status = first(sp.status);
  const filters: CustomerFilters = {
    q: (first(sp.q) ?? "").trim().slice(0, 100),
    status: status === "inactive" || status === "all" ? status : "active",
  };
  // branch-aware like the shell (R42): with a current branch, the customers open to it; none chosen = every customer the member sees
  const branchId = currentBranchId(sp, shell.branches);
  const [list, aging] = await Promise.all([
    salesService.customerList(companyId, { q: filters.q, status: filters.status, branchId }),
    // what each one owes: only for sales.customers.view (the aging RPC's own permission); the others see no figure
    shell.can.customersView ? salesService.arAging(companyId) : null,
  ]);
  const balances = aging ? new Map(aging.rows.map((r) => [r.customer_id, r.balance])) : undefined;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={t("title")} intro={t("intro")}
        actions={canManage ? <Button variant="primary" icon="plus" href={`/${companyId}/sales/customers/new`}>{t("add")}</Button> : undefined} />
      <CustomersList companyId={companyId} rows={list.rows} more={list.more} filters={filters} balances={balances} canManage={canManage}
        balancesCut={aging?.truncated ? aging.rows.length : undefined} branchScoped={!!branchId}
        keep={branchId ? { [BRANCH_PARAM]: branchId } : {}} />
    </Stack>
  );
}
