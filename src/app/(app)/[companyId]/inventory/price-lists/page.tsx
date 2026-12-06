import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { PriceListsManager } from "@/features/inventory/components/PriceListsManager";
import { inventoryService } from "@/features/inventory/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params }: PageProps<"/[companyId]/inventory/price-lists">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.inventory) return <NoPermission />;
  const t = await getTranslations("inventory.priceLists");
  const [lists, categories] = await Promise.all([inventoryService.listPriceLists(companyId), inventoryService.listCategories(companyId)]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("title")}</h1>
      </div>
      <PriceListsManager companyId={companyId} lists={lists} categories={categories} canManage={shell.can.pricesManage} />
    </div>
  );
}
