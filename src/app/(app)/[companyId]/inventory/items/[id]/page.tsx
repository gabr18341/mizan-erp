import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ItemForm } from "@/features/inventory/components/ItemForm";
import { ItemImageCard } from "@/features/inventory/components/ItemImageCard";
import { ItemStockCard } from "@/features/inventory/components/ItemStockCard";
import { nameOf } from "@/features/inventory/components/format";
import { inventoryService } from "@/features/inventory/service";
import { ReturnBanner } from "@/components/ReturnBanner";
import { shellBranch } from "@/lib/branch/current-branch";
import { stockScope } from "../../reports/report-ctx";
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
  // T007 Task 6: the stock table follows the shell's branch (one rule with the inventory reports) and is read with the first reads
  // (a service item's answer is simply not shown)
  const branchId = shellBranch(sp, shell).current;
  const [t, locale, item, categories, units, priceLists, taxes, costT, stockRows, scope, brands, suppliers] = await Promise.all([
    getTranslations("inventory.item"),
    getLocale(),
    inventoryService.getItem(companyId, id, { costVisible }),
    inventoryService.listCategories(companyId),
    inventoryService.listUnits(companyId),
    inventoryService.listPriceLists(companyId),
    inventoryService.listTaxes(companyId),
    costVisible ? getTranslations("inventoryCost") : Promise.resolve(null),
    inventoryService.itemWarehouseBalances(companyId, id, branchId),
    stockScope(shell, sp),
    inventoryService.listBrands(companyId),
    inventoryService.listSupplierOptions(companyId),
  ]);
  if (!item) notFound();
  // The pound price of a dollar item is the server's (item_lookup); nothing is computed in the page.
  const sdg = item.priceCurrency === "USD" ? await inventoryService.sdgPrices(companyId, item, priceLists, shell.branches.find((b) => b.isActive)?.id) : undefined;
  const stock = item.kind === "stock" ? stockRows : null;
  // listUnits reads every unit, inactive ones included, so an item whose base unit was stopped still shows it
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
          scopeLabel={scope.scopeLabel} branchId={scope.branchId} />
      ) : null}
      <ItemImageCard companyId={companyId} itemId={item.id} name={nameOf(item, locale)} path={item.more?.imagePath ?? null} canManage={shell.can.itemsManage} />
      <ItemForm companyId={companyId} detail={item} brands={brands} suppliers={suppliers} categories={categories} units={units} priceLists={priceLists} taxes={taxes}
        branches={shell.branches.filter((b) => b.isActive)} canManage={shell.can.itemsManage} canPrices={shell.can.pricesManage} costVisible={costVisible}
        costLabels={costT ? { avgColumn: costT("avgColumn"), lastColumn: costT("lastColumn"), title: costT("title"), avg: costT("avg"), last: costT("last"), none: costT("none") } : undefined}
        sdg={sdg} justSaved={sp.saved === "again" ? "again" : sp.saved === "1"} />
    </div>
  );
}
