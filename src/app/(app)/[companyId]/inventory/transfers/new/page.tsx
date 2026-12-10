import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { TransferNewView } from "@/features/inventory/components/stock/views-transfer-new";
import { stockService } from "@/features/inventory/service";
import { defaultWarehouse, stockCtx } from "../../stock-ctx";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/transfers/new">) {
  return <Suspense fallback={<RouteSkeleton variant="form" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "transfers");
  if (!loaded || !loaded.shell.can.stockTransfer) return <NoPermission />;
  const [warehouses, destinations] = await Promise.all([stockService.warehouses(companyId), stockService.transferDestinations(companyId)]);
  return <TransferNewView ctx={loaded.ctx} warehouses={warehouses} destinations={destinations} defaultWarehouseId={defaultWarehouse(warehouses, loaded.shell, loaded.ctx)} />;
}
