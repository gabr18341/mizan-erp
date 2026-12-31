import { notFound } from "next/navigation";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { ReceiptNoteView } from "@/features/inventory/components/receipts/views-receipts";
import { stockService } from "@/features/inventory/service";
import { uuidParam } from "@/lib/inventory/deliveries";
import { canReadGoodsReceipts } from "@/lib/nav/sections";
import { companyLetterhead } from "../../../print-letterhead";
import { slipCtx } from "../../slips-ctx";
import { refused } from "../../voucher-pages-common";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/receipts/[id]">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const loaded = await slipCtx(companyId, sp);
  if (!loaded || !canReadGoodsReceipts(loaded.shell.can)) return <NoPermission />;
  if (!uuidParam(id)) notFound();
  const note = await stockService.receiptNote(companyId, id);
  if (!note) notFound();
  // what came in with it is its slip, with the invoice's number and the supplier's name (a storekeeper reads neither table): of the goods of an invoice that brought them, the invoice's in this warehouse
  const later = note.kind === "later";
  const [slip, letterhead, load] = await Promise.all([
    stockService.slip(companyId, { sourceType: later ? "receipt_note" : "purchase_invoice", sourceId: later ? note.id : note.invoiceId, warehouseId: note.warehouseId, direction: "in" }), companyLetterhead(companyId),
    later && loaded.shell.can.goodsReceiptPost ? stockService.receiptLoad(companyId, note.invoiceId) : null,
  ]);
  if (!slip.ok) return refused(slip);
  return <ReceiptNoteView ctx={loaded.ctx} note={note} slip={slip.data} letterhead={letterhead}
    moreToReceive={!!load?.ok && load.data.status === "posted" && load.data.warehouses.length > 0} />;
}
