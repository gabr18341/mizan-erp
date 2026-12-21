import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { OrderView } from "@/features/purchases/components/OrderView";
import { purchasesService } from "@/features/purchases/service";
import { withReturn } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";
import { companyLetterhead } from "../../../print-letterhead";

export default function OrderPage({ params, searchParams }: PageProps<"/[companyId]/purchases/orders/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Order params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Order({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseOrder || c.purchaseInvoice));
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const [order, letterhead] = await Promise.all([purchasesService.order(companyId, id), companyLetterhead(companyId)]);
  if (!order) notFound();
  // «أضف الهاتف» (owner's navigation rule): the supplier's card with the phone focused, then back to this order
  const here = `/${companyId}/purchases/orders/${id}`;
  const phoneHref = shell.can.suppliersManage ? withReturn(`/${companyId}/purchases/suppliers/${order.supplierId}`, here, { focus: "phone" }) : null;
  return <OrderView companyId={companyId} order={order} saved={sp.saved === "1"} phoneHref={phoneHref}
    can={{ write: !!shell.can.purchaseOrder, invoice: !!shell.can.purchaseInvoice }} letterhead={letterhead} />;
}
