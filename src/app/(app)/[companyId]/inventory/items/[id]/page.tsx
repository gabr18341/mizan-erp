import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ItemForm } from "@/features/inventory/components/ItemForm";
import { ItemStockCard } from "@/features/inventory/components/ItemStockCard";
import { nameOf } from "@/features/inventory/components/format";
import { inventoryService } from "@/features/inventory/service";
import { ReturnBanner } from "@/components/ReturnBanner";
import { currentBranchId } from "@/lib/branch/current-branch";
import { getShell } from "../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/items/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Body params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.inventory) return <NoPermission />;
  if (!z.uuid().safeParse(id).success) notFound();

  const costVisible = shell.can.costView;
  const [t, locale, item, categories, units, priceLists, taxes, costT] = await Promise.all([
    getTranslations("inventory.item"),
    getLocale(),
    inventoryService.getItem(companyId, id, { costVisible }),
    inventoryService.listCategories(companyId),
    inventoryService.listUnits(companyId),
    inventoryService.listPriceLists(companyId),
    inventoryService.listTaxes(companyId),
    costVisible ? getTranslations("inventoryCost") : Promise.resolve(null),
  ]);
  if (!item) notFound();
  // The pound price of a dollar item is the server's (item_lookup); nothing is computed in the page.
  // T007 Task 6: a stock item's balance per warehouse (the member's warehouses, RLS), read beside the dollar prices
  const [sdg, stock] = await Promise.all([
    item.priceCurrency === "USD" ? inventoryService.sdgPrices(companyId, item, priceLists, shell.branches.find((b) => b.isActive)?.id) : Promise.resolve(undefined),
    item.kind === "stock" ? inventoryService.itemWarehouseBalances(companyId, item.id) : Promise.resolve(null),
  ]);
  const baseUnit = units.find((u) => u.id === item.baseUnitId);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{nameOf(item, locale)}</h1>
      </div>
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      {stock ? (
        <ItemStockCard companyId={companyId} itemCode={item.code} unitName={baseUnit ? nameOf(baseUnit, locale) : ""} rows={stock}
          mine={!shell.allBranches} branchId={currentBranchId(sp, shell.branches)} />
      ) : null}
      <ItemForm companyId={companyId} detail={item} categories={categories} units={units} priceLists={priceLists} taxes={taxes}
        branches={shell.branches.filter((b) => b.isActive)} canManage={shell.can.itemsManage} canPrices={shell.can.pricesManage} costVisible={costVisible}
        costLabels={costT ? { avgColumn: costT("avgColumn"), lastColumn: costT("lastColumn"), title: costT("title"), avg: costT("avg"), last: costT("last"), none: costT("none") } : undefined}
        sdg={sdg} justSaved={sp.saved === "1"} />
    </div>
  );
}
