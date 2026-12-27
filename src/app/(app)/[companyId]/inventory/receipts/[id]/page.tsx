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
  // the goods came in with the invoice: its slip in this warehouse has them, the invoice's number and the supplier's name (a storekeeper reads neither table)
  const [slip, letterhead] = await Promise.all([
    stockService.slip(companyId, { sourceType: "purchase_invoice", sourceId: note.invoiceId, warehouseId: note.warehouseId, direction: "in" }), companyLetterhead(companyId),
  ]);
  if (!slip.ok) return refused(slip);
  return <ReceiptNoteView ctx={loaded.ctx} note={note} slip={slip.data} letterhead={letterhead} />;
}
