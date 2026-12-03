import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { WriteOffListView } from "@/features/inventory/components/stock/views-writeoffs";
import { stockService } from "@/features/inventory/service";
import { stockCtx, tabOf } from "../stock-ctx";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/write-offs">) {
  return <Suspense fallback={null}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "writeOffs");
  if (!loaded) return <NoPermission />;
  const tab = tabOf(sp, ["drafts", "posted", "all"] as const, "drafts");
  const branchId = loaded.ctx.branch ?? undefined;
  const [rows, names] = await Promise.all([
    stockService.adjustments(companyId, tab === "drafts" ? { branchId, status: ["draft"], limit: 100 } : tab === "posted" ? { branchId, status: ["posted", "reversed"], limit: 100 } : { branchId, limit: 100 }),
    stockService.names(companyId, { itemIds: [], batchIds: [] }),
  ]);
  return <WriteOffListView ctx={loaded.ctx} rows={rows} names={names} tab={tab} />;
}
