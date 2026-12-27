import { notFound } from "next/navigation";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { ReceiptPapersView } from "@/features/inventory/components/receipts/views-receipts";
import { stockService } from "@/features/inventory/service";
import { uuidParam } from "@/lib/inventory/deliveries";
import { canReadGoodsReceipts } from "@/lib/nav/sections";
import { companyLetterhead } from "../../../print-letterhead";
import { slipCtx } from "../../slips-ctx";
import { refused } from "../../voucher-pages-common";

/** /inventory/receipts/print?invoice=<id> «اطبع كل الأذون»: a sheet for each paper of the purchase that stands (one read: its slips). */
export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/receipts/print">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await slipCtx(companyId, sp);
  if (!loaded || !canReadGoodsReceipts(loaded.shell.can)) return <NoPermission />;
  const invoiceId = uuidParam(sp.invoice);
  if (!invoiceId) notFound();
  const [slips, letterhead] = await Promise.all([stockService.slips(companyId, { sourceId: invoiceId, lines: true, limit: 100 }), companyLetterhead(companyId)]);
  if (!slips.ok) return refused(slips);
  // by their numbers, as they were given
  const papers = slips.data.rows.filter((s) => (s.sourceType === "purchase_invoice" || s.sourceType === "receipt_note") && s.note && s.direction === "in" && !s.cancelled).sort((a, b) => a.note!.number.localeCompare(b.note!.number, "en"));
  return <ReceiptPapersView ctx={loaded.ctx} slips={papers} letterhead={letterhead} invoiceId={invoiceId} />;
}
