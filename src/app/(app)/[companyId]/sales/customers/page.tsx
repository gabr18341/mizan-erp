import { getTranslations } from "next-intl/server";
import { ReturnBanner } from "@/components/ReturnBanner";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Button } from "@/components/ui/Button";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { CustomersList } from "@/features/sales/components/CustomersList";
import type { CustomerFilters } from "@/features/sales/components/CustomersList";
import { salesService } from "@/features/sales/service";
import { BRANCH_PARAM, currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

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
  const [t, ts, te, shell] = await Promise.all([getTranslations("sales.customers"), getTranslations("sales"), getTranslations("exports"), getShell(companyId)]);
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
  const scope = branchScope(shell, sp, `/${companyId}/sales/customers`);
  const back = safeReturnPath(sp[RETURN_PARAM], companyId);
  const balances = aging ? new Map(aging.rows.map((r) => [r.customer_id, r.balance])) : undefined;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={t("title")} intro={t("intro")}
        actions={(
          <Actions>
            {canManage ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/customers/new`, branchId)}>{t("add")}</Button> : null}
            {/* the customers import (T005 Task 11, carry 2) */}
            {canManage ? <Button icon="upload" href={hrefWithBranch(`/${companyId}/sales/customers/import`, branchId)}>{t("import")}</Button> : null}
            {/* the Excel (CSV) of this list: the same search, status and branch */}
            <NoPrint><DownloadLink variant="button" href={`/api/sales/export/customers?company=${companyId}&q=${encodeURIComponent(filters.q)}&status=${filters.status}${branchId ? `&branch=${branchId}` : ""}`}>{te("download")}</DownloadLink></NoPrint>
          </Actions>
        )} />
      {/* opened from «شاشة العملاء» to enter an opening balance (review N3 I-3): the way back, kept by the filters and the rows */}
      <ReturnBanner companyId={companyId} searchParams={sp} />
      <BranchNote scope={scope} />
      <CustomersList companyId={companyId} back={back} rows={list.rows} more={list.more} filters={filters} balances={balances} canManage={canManage}
        balancesCut={aging?.truncated ? aging.rows.length : undefined} scope={scope}
        keep={{ ...(branchId ? { [BRANCH_PARAM]: branchId } : {}), ...(back ? { [RETURN_PARAM]: back } : {}) }} />
    </Stack>
  );
}
