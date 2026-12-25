import { notFound } from "next/navigation";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { NotePapersView } from "@/features/inventory/components/deliveries/views-deliveries";
import { stockService } from "@/features/inventory/service";
import { uuidParam } from "@/lib/inventory/deliveries";
import { companyLetterhead } from "../../../print-letterhead";
import { refused } from "../../voucher-pages-common";
import { deliveryCtx } from "../delivery-ctx";

/** /inventory/deliveries/print?invoice=<id> «اطبع كل الأذون»: a sheet for each paper of the sale that stands (one read: the slips of the invoice are those of its notes). */
export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/deliveries/print">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await deliveryCtx(companyId, sp);
  if (!loaded) return <NoPermission />;
  const invoiceId = uuidParam(sp.invoice);
  if (!invoiceId) notFound();
  const [slips, letterhead] = await Promise.all([stockService.slips(companyId, { sourceId: invoiceId, lines: true, limit: 100 }), companyLetterhead(companyId)]);
  if (!slips.ok) return refused(slips);
  // the oldest note first, as they were handed over
  const papers = slips.data.rows.filter((s) => s.note && s.direction === "out" && !s.cancelled).reverse();
  return <NotePapersView ctx={loaded.ctx} slips={papers} letterhead={letterhead} invoiceId={invoiceId} />;
}
