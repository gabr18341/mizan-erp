import { Suspense } from "react";
import { WithReturn } from "@/components/ReturnBanner";
import { NoPermission } from "@/components/NoPermission";
import { CountNewView } from "@/features/inventory/components/stock/views-counts";
import { inventoryService, stockService } from "@/features/inventory/service";
import { correctionAsked } from "@/lib/inventory/counts";
import { itemLabel } from "@/features/inventory/components/stock/stock-format";
import { getLocale } from "next-intl/server";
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
  // «صحّح الجرد» (T014) carries the warehouse and the items: what he may not see or is no longer there is left out, and he can still change both
  const asked = correctionAsked(sp);
  const there = asked && warehouses.some((w) => w.id === asked.warehouseId) ? asked : null;
  const [names, locale] = await Promise.all([there ? stockService.names(companyId, { itemIds: there.itemIds, batchIds: [] }) : null, getLocale()]);
  const chosen = there && names ? there.itemIds.filter((id) => names.items[id]).map((id) => ({ id, label: itemLabel(names, id, locale) })) : [];
  return <WithReturn companyId={companyId} sp={sp}><CountNewView ctx={loaded.ctx} warehouses={warehouses} categories={categories} defaultWarehouseId={there?.warehouseId ?? defaultWarehouse(warehouses, loaded.shell, loaded.ctx)} chosen={chosen.length ? chosen : undefined} /></WithReturn>;
}
