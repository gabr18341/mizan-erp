import { notFound } from "next/navigation";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { ReceiptNoteView } from "@/features/inventory/components/receipts/views-receipts";
import { stockService } from "@/features/inventory/service";
import { DistributionsSection } from "@/features/purchases/components/Distributions";
import { purchasesService } from "@/features/purchases/service";
import { currentBranchId } from "@/lib/branch/current-branch";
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
  // T013 PR 4a: what expenses were distributed over its shipment, only for who sees costs and reads purchases. Nobody else is sent any of it
  const can = loaded.shell.can;
  const shipment = later && can.costView && (can.purchaseInvoice || can.purchaseOrder) ? await Promise.all([purchasesService.invoice(companyId, note.invoiceId), purchasesService.distributions(companyId, note.invoiceId),
    purchasesService.noteLineIds(companyId, note.id), purchasesService.currentUserId()]) : null;
  const inv = shipment?.[0];
  return <ReceiptNoteView ctx={loaded.ctx} note={note} slip={slip.data} letterhead={letterhead}
    expenses={shipment && inv ? <DistributionsSection companyId={companyId} branch={currentBranchId(sp, loaded.shell.branches)} rows={shipment[1]} invoiceId={inv.id} userId={shipment[3]} canAct={inv.status === "posted" && !!can.purchaseInvoice}
      isImport={!!inv.importOf?.isImport} opens={{ journals: !!can.journal, vouchers: !!(can.vouchers || can.expense), bills: true }} branchId={inv.branchId} may={{ pay: !!can.expense, rate: !!can.purchaseRate }} note={{ id: note.id, lines: inv.lines.filter((l) => shipment[2].includes(l.id)).map((l) => ({ id: l.id, name: l.itemName })) }} /> : null}
    moreToReceive={!!load?.ok && load.data.status === "posted" && load.data.warehouses.length > 0} />;
}
