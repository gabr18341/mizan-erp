import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { TransferDocView } from "@/features/inventory/components/stock/views-transfers";
import { stockService } from "@/features/inventory/service";
import { isUuid, stockCtx } from "../../stock-ctx";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/transfers/[id]">) {
  return <Suspense fallback={null}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "transfers");
  if (!loaded) return <NoPermission />;
  if (!isUuid(id)) notFound();
  const doc = await stockService.transfer(companyId, id);
  if (!doc) notFound();
  const [names, warehouses, destinations, approvers] = await Promise.all([
    stockService.names(companyId, { itemIds: doc.lines.map((l) => l.itemId), batchIds: doc.lines.flatMap((l) => (l.batchId ? [l.batchId] : [])) })
      .then((n) => (loaded.ctx.can.transfer ? stockService.withDestinationNames(companyId, n) : n)),
    doc.status === "draft" ? stockService.warehouses(companyId) : Promise.resolve([]),
    doc.status === "draft" ? stockService.transferDestinations(companyId) : Promise.resolve([]),
    // a shortage is approved by someone over the SOURCE branch (the one that bears it), never the receiver
    doc.status === "sent" && loaded.ctx.me?.role !== "owner" ? stockService.approvers(companyId, doc.sourceBranchId, { userIds: loaded.ctx.me ? [loaded.ctx.me.userId] : [] }) : Promise.resolve([]),
  ]);
  return <TransferDocView ctx={loaded.ctx} doc={doc} names={names} warehouses={warehouses} destinations={destinations} approvers={approvers} />;
}
