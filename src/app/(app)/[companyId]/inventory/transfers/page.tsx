import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { TransferListView } from "@/features/inventory/components/stock/views-transfers";
import { STOCK_LIST_CAP, outgoingBranches } from "@/features/inventory/components/stock/stock-model";
import { stockService } from "@/features/inventory/service";
import { listCtx, stockCtx, tabOf } from "../stock-ctx";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/transfers">) {
  return <Suspense fallback={<RouteSkeleton variant="list" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "transfers");
  if (!loaded) return <NoPermission />;
  const { ctx } = loaded;
  const tab = tabOf(sp, ["outgoing", "incoming", "all"] as const, "outgoing");
  // without a current branch, a member limited to some branches sees the outgoing and incoming of EVERY branch he covers (m-k)
  const branches = outgoingBranches(ctx.branch, loaded.shell.allBranches, loaded.shell.branches);
  const [rows, names] = await Promise.all([
    stockService.transfers(companyId, tab === "outgoing" ? { sourceBranchIds: branches, limit: STOCK_LIST_CAP }
      : tab === "incoming" ? { destBranchIds: branches, status: ["sent", "received"], limit: STOCK_LIST_CAP } : { eitherBranchId: ctx.branch, limit: STOCK_LIST_CAP }),
    ctx.can.transfer
      ? Promise.all([stockService.names(companyId, { itemIds: [], batchIds: [] }), stockService.transferDestinations(companyId)]).then(([n, d]) => stockService.withDestinationNames(n, d))
      : stockService.names(companyId, { itemIds: [], batchIds: [] }),
  ]);
  return <TransferListView ctx={listCtx(loaded, sp, "transfers")} rows={rows} names={names} tab={tab} />;
}
