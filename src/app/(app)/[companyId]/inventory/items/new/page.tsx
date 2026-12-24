import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ItemForm } from "@/features/inventory/components/ItemForm";
import { inventoryService } from "@/features/inventory/service";
import { ReturnBanner } from "@/components/ReturnBanner";
import { getShell } from "../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/items/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Body params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.itemsManage) return <NoPermission />;
  const [t, categories, units, priceLists, taxes, brands, suppliers] = await Promise.all([
    getTranslations("inventory.item"),
    inventoryService.listCategories(companyId),
    inventoryService.listUnits(companyId),
    inventoryService.listPriceLists(companyId),
    inventoryService.listTaxes(companyId),
    inventoryService.listBrands(companyId),
    inventoryService.listSupplierOptions(companyId),
  ]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("newTitle")}</h1>
      </div>
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <ItemForm companyId={companyId} detail={null} brands={brands} suppliers={suppliers} categories={categories} units={units} priceLists={priceLists} taxes={taxes}
        branches={shell.branches.filter((b) => b.isActive)} canManage canPrices={shell.can.pricesManage} costVisible={false} />
    </div>
  );
}
