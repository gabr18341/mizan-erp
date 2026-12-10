import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ItemForm } from "@/features/inventory/components/ItemForm";
import { inventoryService } from "@/features/inventory/service";
import { getShell } from "../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params }: PageProps<"/[companyId]/inventory/items/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.itemsManage) return <NoPermission />;
  const [t, categories, units, priceLists, taxes] = await Promise.all([
    getTranslations("inventory.item"),
    inventoryService.listCategories(companyId),
    inventoryService.listUnits(companyId),
    inventoryService.listPriceLists(companyId),
    inventoryService.listTaxes(companyId),
  ]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("newTitle")}</h1>
      </div>
      <ItemForm companyId={companyId} detail={null} categories={categories} units={units} priceLists={priceLists} taxes={taxes}
        branches={shell.branches.filter((b) => b.isActive)} canManage canPrices={shell.can.pricesManage} costVisible={false} />
    </div>
  );
}
