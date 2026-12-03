import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { WriteOffDocView } from "@/features/inventory/components/stock/views-writeoffs";
import { stockService } from "@/features/inventory/service";
import { isUuid, stockCtx } from "../../stock-ctx";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/write-offs/[id]">) {
  return <Suspense fallback={null}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "writeOffs");
  if (!loaded) return <NoPermission />;
  if (!isUuid(id)) notFound();
  // the version and the lines come from one read: an approval is asked for exactly what is shown (post-v<n>)
  const doc = await stockService.adjustment(companyId, id);
  if (!doc) notFound();
  const needApprovers = (doc.status === "draft" || doc.status === "posted") && doc.kind === "write_off";
  const [names, warehouses, approvers] = await Promise.all([
    stockService.names(companyId, { itemIds: doc.lines.map((l) => l.itemId), batchIds: doc.lines.flatMap((l) => (l.batchId ? [l.batchId] : [])) }),
    doc.status === "draft" ? stockService.warehouses(companyId) : Promise.resolve([]),
    needApprovers ? stockService.approvers(companyId, doc.branchId, loaded.ctx.me?.userId) : Promise.resolve([]),
  ]);
  // makers cannot approve their own content (the RPC refuses their token too): leave them out of the list
  const makers = new Set(doc.makers);
  const people = Object.values(names.people);
  const approverList = approvers.filter((a) => !people.some((p) => p.memberId === a.memberId && makers.has(p.userId)));
  return <WriteOffDocView ctx={loaded.ctx} doc={doc} names={names} warehouses={warehouses} approvers={approverList} />;
}
