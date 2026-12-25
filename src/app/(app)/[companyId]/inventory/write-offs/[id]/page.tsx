import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { WriteOffDocView } from "@/features/inventory/components/stock/views-writeoff-doc";
import { stockService } from "@/features/inventory/service";
import { isUuid, stockCtx } from "../../stock-ctx";
import { WithSlips } from "../../../with-slips";
import { companyLetterhead } from "../../../print-letterhead";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/write-offs/[id]">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "writeOffs");
  if (!loaded) return <NoPermission />;
  if (!isUuid(id)) notFound();
  // the version and the lines come from one read: an approval is asked for exactly what is shown (post-v<n>)
  const [doc, letterhead] = await Promise.all([stockService.adjustment(companyId, id), companyLetterhead(companyId)]);
  if (!doc) notFound();
  const needApprovers = (doc.status === "draft" || doc.status === "posted") && doc.kind === "write_off";
  // everyone the RPC refuses for this document is left out (I-7): the caller and the makers; on a reversal also whoever posted or
  // approved the original (R37 m-2)
  const exclude = {
    userIds: [...(loaded.ctx.me ? [loaded.ctx.me.userId] : []), ...doc.makers, ...(doc.status === "posted" && doc.postedBy ? [doc.postedBy] : [])],
    memberIds: doc.status === "posted" && doc.approvedBy ? [doc.approvedBy] : [],
  };
  const [names, warehouses, approvers] = await Promise.all([
    stockService.names(companyId, { itemIds: doc.lines.map((l) => l.itemId), batchIds: doc.lines.flatMap((l) => (l.batchId ? [l.batchId] : [])) }),
    doc.status === "draft" ? stockService.warehouses(companyId) : Promise.resolve([]),
    needApprovers ? stockService.approvers(companyId, doc.branchId, exclude) : Promise.resolve([]),
  ]);
  return <WithSlips companyId={companyId} sp={sp} sourceId={id} moved={doc.status !== "draft"}><WriteOffDocView ctx={loaded.ctx} doc={doc} names={names} warehouses={warehouses} approvers={approvers} letterhead={letterhead} /></WithSlips>;
}
