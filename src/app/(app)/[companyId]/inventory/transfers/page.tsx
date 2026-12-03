import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { TransferListView } from "@/features/inventory/components/stock/views-transfers";
import { STOCK_LIST_CAP } from "@/features/inventory/components/stock/stock-model";
import { stockService } from "@/features/inventory/service";
import { documentBranchId } from "@/lib/branch/current-branch";
import { stockCtx, tabOf } from "../stock-ctx";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/transfers">) {
  return <Suspense fallback={null}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "transfers");
  if (!loaded) return <NoPermission />;
  const { ctx } = loaded;
  const tab = tabOf(sp, ["outgoing", "incoming", "all"] as const, "outgoing");
  // without a current branch, a member limited to some branches sees his first branch's outgoing and incoming (minor 3)
  const branch = ctx.branch ?? (loaded.shell.allBranches ? undefined : documentBranchId(null, loaded.shell.branches) ?? undefined);
  const [rows, names] = await Promise.all([
    stockService.transfers(companyId, tab === "outgoing" ? { sourceBranchId: branch, limit: STOCK_LIST_CAP }
      : tab === "incoming" ? { destBranchId: branch, status: ["sent", "received"], limit: STOCK_LIST_CAP } : { limit: STOCK_LIST_CAP }),
    stockService.names(companyId, { itemIds: [], batchIds: [] }),
  ]);
  return <TransferListView ctx={ctx} rows={rows} names={names} tab={tab} />;
}
