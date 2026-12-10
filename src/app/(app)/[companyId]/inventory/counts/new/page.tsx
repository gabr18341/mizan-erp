import { Suspense } from "react";
import { WithReturn } from "@/components/ReturnBanner";
import { NoPermission } from "@/components/NoPermission";
import { CountNewView } from "@/features/inventory/components/stock/views-counts";
import { inventoryService, stockService } from "@/features/inventory/service";
import { defaultWarehouse, stockCtx } from "../../stock-ctx";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/counts/new">) {
  return <Suspense fallback={<RouteSkeleton variant="form" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "counts");
  if (!loaded || !loaded.shell.can.stockCount) return <NoPermission />;
  const [warehouses, categories] = await Promise.all([stockService.warehouses(companyId), inventoryService.listCategories(companyId)]);
  return <WithReturn companyId={companyId} sp={sp}><CountNewView ctx={loaded.ctx} warehouses={warehouses} categories={categories} defaultWarehouseId={defaultWarehouse(warehouses, loaded.shell, loaded.ctx)} /></WithReturn>;
}
