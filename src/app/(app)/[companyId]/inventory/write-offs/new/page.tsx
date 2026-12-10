import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { WriteOffNewView } from "@/features/inventory/components/stock/views-writeoff-new";
import { stockService } from "@/features/inventory/service";
import { defaultWarehouse, stockCtx } from "../../stock-ctx";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/write-offs/new">) {
  return <Suspense fallback={<RouteSkeleton variant="form" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "writeOffs");
  if (!loaded || !loaded.shell.can.stockTransfer) return <NoPermission />;
  const warehouses = await stockService.warehouses(companyId);
  return <WriteOffNewView ctx={loaded.ctx} warehouses={warehouses} defaultWarehouseId={defaultWarehouse(warehouses, loaded.shell, loaded.ctx)} />;
}
