import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { LabelsPrint } from "@/features/inventory/components/LabelsPrint";
import { inventoryService } from "@/features/inventory/service";
import { getShell } from "../../shell-data";

export default function Page({ params }: PageProps<"/[companyId]/inventory/labels">) {
  return (
    <Suspense fallback={null}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.inventory) return <NoPermission />;
  const [t, priceLists] = await Promise.all([getTranslations("inventory.labels"), inventoryService.listPriceLists(companyId)]);
  return (
    <Stack gap="lg">
      <PageHeader noPrint eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <LabelsPrint companyId={companyId} priceLists={priceLists} branchId={shell.branches.find((b) => b.isActive)?.id} />
    </Stack>
  );
}
