import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { WarehousesManager } from "@/features/platform/components/WarehousesManager";
import { platformService } from "@/features/platform/service";
import { currentBranchId, documentBranchId } from "@/lib/branch/current-branch";
import { ReturnBanner } from "@/components/ReturnBanner";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function WarehousesPage({ params, searchParams }: PageProps<"/[companyId]/inventory/warehouses">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Warehouses params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Warehouses({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  // Every inventory member reads the list (RLS: the warehouses of the branches they cover); only settings.manage changes it.
  // The link only mirrors what the RPC allows: warehouse_upsert authorizes every change.
  if (!shell || (!shell.can.inventory && !shell.can.settings)) return <NoPermission />; // checked before any list is read
  const current = currentBranchId(sp, shell.branches); // R42: the shell's current branch
  const [t, warehouses] = await Promise.all([getTranslations("inventory.warehouses"), platformService.listWarehouses(companyId, current)]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <BranchNote scope={branchScope(shell, sp, `/${companyId}/inventory/warehouses`)} />
      <WarehousesManager
        companyId={companyId} branches={shell.branches} warehouses={warehouses} canManage={shell.can.settings}
        current={current} defaultBranch={documentBranchId(current, shell.branches)}
      />
    </Stack>
  );
}
