import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { WriteOffListView } from "@/features/inventory/components/stock/views-writeoffs";
import { STOCK_LIST_CAP } from "@/features/inventory/components/stock/stock-model";
import { stockService } from "@/features/inventory/service";
import { listCtx, stockCtx, tabOf } from "../stock-ctx";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/write-offs">) {
  return <Suspense fallback={<RouteSkeleton variant="list" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "writeOffs");
  if (!loaded) return <NoPermission />;
  const tab = tabOf(sp, ["drafts", "posted", "all"] as const, "drafts");
  const branchId = loaded.ctx.branch ?? undefined;
  const [rows, names] = await Promise.all([
    stockService.adjustments(companyId, tab === "drafts" ? { branchId, status: ["draft"], limit: STOCK_LIST_CAP } : tab === "posted" ? { branchId, status: ["posted", "reversed"], limit: STOCK_LIST_CAP } : { branchId, limit: STOCK_LIST_CAP }),
    stockService.names(companyId, { itemIds: [], batchIds: [] }),
  ]);
  return <WriteOffListView ctx={listCtx(loaded, sp, "write-offs")} rows={rows} names={names} tab={tab} />;
}
