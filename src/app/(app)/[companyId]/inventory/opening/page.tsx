import { getTranslations } from "next-intl/server";
import { WithReturn } from "@/components/ReturnBanner";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { OpeningListView, OpeningRestrictedView } from "@/features/inventory/components/stock/views-opening";
import { OPENING_HISTORY_CAP } from "@/features/inventory/components/stock/stock-model";
import { stockService } from "@/features/inventory/service";
import { getShell } from "../../shell-data";
import { defaultWarehouse, listCtx, stockCtx } from "../stock-ctx";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/opening">) {
  return <Suspense fallback={<RouteSkeleton variant="list" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "opening");
  if (!loaded) {
    // inventory.opening without inventory.cost.view: say why (entering opening stock is entering cost); nothing else is read
    const shell = await getShell(companyId);
    return shell?.can.stockOpening ? <OpeningRestrictedView /> : <NoPermission />;
  }
  const [rows, warehouses, cost] = await Promise.all([
    stockService.openings(companyId, OPENING_HISTORY_CAP, loaded.ctx.branch), stockService.warehouses(companyId), getTranslations("inventoryCost.opening"),
  ]);
  return <WithReturn companyId={companyId} sp={sp}><OpeningListView ctx={listCtx(loaded, sp, "opening")} rows={rows} warehouses={warehouses} defaultWarehouseId={defaultWarehouse(warehouses, loaded.shell, loaded.ctx)} cost={{ unitCost: cost("unitCost"), value: cost.raw("value") as string }} /></WithReturn>;
}
