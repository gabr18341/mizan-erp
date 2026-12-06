import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { LabelsPrint } from "@/features/inventory/components/LabelsPrint";
import { inventoryService } from "@/features/inventory/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/labels">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Body params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.inventory) return <NoPermission />;
  const [t, priceLists] = await Promise.all([getTranslations("inventory.labels"), inventoryService.listPriceLists(companyId)]);
  return (
    <Stack gap="lg">
      <PageHeader noPrint eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <LabelsPrint companyId={companyId} priceLists={priceLists} branches={shell.branches} defaultBranchId={currentBranchId(sp, shell.branches)} />
    </Stack>
  );
}
