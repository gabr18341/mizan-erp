import { notFound } from "next/navigation";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { DeliveryNoteView } from "@/features/inventory/components/deliveries/views-deliveries";
import { stockService } from "@/features/inventory/service";
import { uuidParam } from "@/lib/inventory/deliveries";
import { companyLetterhead } from "../../../print-letterhead";
import { refused } from "../../voucher-pages-common";
import { deliveryCtx } from "../delivery-ctx";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/deliveries/[id]">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const loaded = await deliveryCtx(companyId, sp);
  if (!loaded) return <NoPermission />;
  if (!uuidParam(id)) notFound();
  const note = await stockService.deliveryNote(companyId, id);
  if (!note) notFound();
  // what left with it is its slip: the goods of an invoice that delivered at once left with the invoice
  const later = note.kind === "later";
  const [slip, letterhead, load] = await Promise.all([
    stockService.slip(companyId, { sourceType: later ? "delivery_note" : "sales_invoice", sourceId: later ? note.id : note.invoiceId, warehouseId: note.warehouseId, direction: "out" }),
    companyLetterhead(companyId), later ? stockService.deliveryLoad(companyId, note.invoiceId) : null,
  ]);
  if (!slip.ok) return refused(slip);
  const warnings = typeof sp.warn === "string" ? sp.warn.split(".").filter((c) => /^[A-Z_]{3,40}$/.test(c)).slice(0, 10) : [];
  return <DeliveryNoteView ctx={loaded.ctx} note={note} slip={slip.data} letterhead={letterhead} saved={sp.saved === "1"} warnings={warnings}
    moreToDeliver={!!load?.ok && load.data.status === "posted" && load.data.warehouses.length > 0} />;
}
