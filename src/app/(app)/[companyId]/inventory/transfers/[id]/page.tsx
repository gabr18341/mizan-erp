import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { TransferDocView } from "@/features/inventory/components/stock/views-transfer-doc";
import { transferShortages } from "@/lib/inventory/slips";
import { stockService } from "@/features/inventory/service";
import { isUuid, stockCtx } from "../../stock-ctx";
import { WithSlips } from "../../../with-slips";
import { companyLetterhead } from "../../../print-letterhead";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/transfers/[id]">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "transfers");
  if (!loaded) return <NoPermission />;
  if (!isUuid(id)) notFound();
  const [doc, letterhead] = await Promise.all([stockService.transfer(companyId, id), companyLetterhead(companyId)]);
  if (!doc) notFound();
  // the destinations are read once (R53): the draft's «to» list and the names of other branches' warehouses both come from it
  const needDest = doc.status === "draft" || loaded.ctx.can.transfer;
  const [names, warehouses, read, approvers] = await Promise.all([
    stockService.names(companyId, { itemIds: doc.lines.map((l) => l.itemId), batchIds: doc.lines.flatMap((l) => (l.batchId ? [l.batchId] : [])) }),
    doc.status === "draft" ? stockService.warehouses(companyId) : Promise.resolve([]),
    needDest ? stockService.transferDestinations(companyId) : Promise.resolve([]),
    // a shortage is approved by someone over the SOURCE branch (the one that bears it), never the receiver
    doc.status === "sent" && loaded.ctx.me?.role !== "owner" ? stockService.approvers(companyId, doc.sourceBranchId, { userIds: loaded.ctx.me ? [loaded.ctx.me.userId] : [] }) : Promise.resolve([]),
  ]);
  const destinations = doc.status === "draft" ? read : [];
  const allNames = loaded.ctx.can.transfer ? stockService.withDestinationNames(names, read) : names;
  return <WithSlips companyId={companyId} sp={sp} sourceId={id} moved={doc.status !== "draft"} shortages={transferShortages(doc, allNames)}><TransferDocView ctx={loaded.ctx} doc={doc} names={allNames} warehouses={warehouses} destinations={destinations} approvers={approvers} letterhead={letterhead} /></WithSlips>;
}
