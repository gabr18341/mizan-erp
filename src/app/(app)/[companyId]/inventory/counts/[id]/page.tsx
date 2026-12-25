import { notFound } from "next/navigation";
import { WithReturn } from "@/components/ReturnBanner";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { CountDocView } from "@/features/inventory/components/stock/views-counts";
import { inventoryService, stockService } from "@/features/inventory/service";
import { isUuid, stockCtx } from "../../stock-ctx";
import { WithSlips } from "../../../with-slips";
import { companyLetterhead } from "../../../print-letterhead";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/counts/[id]">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "counts");
  if (!loaded) return <NoPermission />;
  if (!isUuid(id)) notFound();
  const [doc, letterhead] = await Promise.all([stockService.count(companyId, id), companyLetterhead(companyId)]);
  if (!doc) notFound();
  const [names, categories, expectation] = await Promise.all([
    stockService.names(companyId, { itemIds: doc.lines.map((l) => l.itemId), batchIds: doc.lines.flatMap((l) => (l.batchId ? [l.batchId] : [])) }),
    inventoryService.listCategories(companyId),
    // R46: the differences the post will make, read again every time the review opens
    doc.status === "submitted" ? stockService.countPreview(companyId, doc.id) : Promise.resolve(undefined),
  ]);
  return <WithReturn companyId={companyId} sp={sp}><WithSlips companyId={companyId} sp={sp} sourceId={id} moved={doc.status === "posted"}><CountDocView ctx={loaded.ctx} doc={doc} names={names} categories={categories} expectation={expectation} letterhead={letterhead} /></WithSlips></WithReturn>;
}
