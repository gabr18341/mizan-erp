import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { OpeningDocView } from "@/features/inventory/components/stock/views-opening-doc";
import { stockService } from "@/features/inventory/service";
import { isUuid, stockCtx } from "../../stock-ctx";
import { WithSlips } from "../../../with-slips";
import { companyLetterhead } from "../../../print-letterhead";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/opening/[id]">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const loaded = await stockCtx(companyId, sp, "opening");
  if (!loaded) return <NoPermission />;
  if (!isUuid(id)) notFound();
  const [doc, letterhead] = await Promise.all([stockService.opening(companyId, id), companyLetterhead(companyId)]);
  if (!doc) notFound();
  const names = await stockService.names(companyId, { itemIds: doc.moves.map((m) => m.itemId), batchIds: doc.moves.flatMap((m) => (m.batchId ? [m.batchId] : [])) });
  return <WithSlips companyId={companyId} sp={sp} sourceId={id} moved><OpeningDocView ctx={loaded.ctx} doc={doc} names={names} letterhead={letterhead} /></WithSlips>;
}
