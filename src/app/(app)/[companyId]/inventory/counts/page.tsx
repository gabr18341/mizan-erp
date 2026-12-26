import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { CountListView } from "@/features/inventory/components/stock/views-counts";
import { STOCK_LIST_CAP } from "@/features/inventory/components/stock/stock-model";
import { inventoryService, stockService } from "@/features/inventory/service";
import { listCtx, stockCtx, tabOf } from "../stock-ctx";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/counts">) {
  return <Suspense fallback={<RouteSkeleton variant="list" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "counts");
  if (!loaded) return <NoPermission />;
  const tab = tabOf(sp, ["open", "done"] as const, "open");
  const [rows, every, categories] = await Promise.all([
    stockService.counts(companyId, { branchId: loaded.ctx.branch ?? undefined, status: tab === "open" ? ["in_progress", "submitted"] : ["posted", "cancelled"], limit: STOCK_LIST_CAP }),
    stockService.lateCounts(companyId),
    inventoryService.listCategories(companyId),
  ]);
  const late = every.filter((c) => !loaded.ctx.branch || c.branchId === loaded.ctx.branch);
  const names = await stockService.names(companyId, { itemIds: late.flatMap((c) => c.items.map((i) => i.itemId)), batchIds: [] });
  return <CountListView late={late} ctx={listCtx(loaded, sp, "counts")} rows={rows} names={names} categories={categories} tab={tab} />;
}
