import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { OrderView } from "@/features/purchases/components/OrderView";
import { purchasesService } from "@/features/purchases/service";
import { withReturn } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";
import { companyLetterhead, issuingBranch } from "../../../print-letterhead";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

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
  const order = await purchasesService.order(companyId, id);
  if (!order) notFound();
  const letterhead = await companyLetterhead(companyId, { seller: order.sellerSnapshot, branch: issuingBranch(shell.branches, order.branchId) });
  // «أضف الهاتف» (owner's navigation rule): the supplier's card with the phone focused, then back to this order
  const here = hrefWithBranch(`/${companyId}/purchases/orders/${id}`, currentBranchId(sp, shell.branches));
  const phoneHref = shell.can.suppliersManage ? hrefWithBranch(withReturn(`/${companyId}/purchases/suppliers/${order.supplierId}`, here, { focus: "phone" }), currentBranchId(sp, shell.branches)) : null;
  return <OrderView companyId={companyId} branch={currentBranchId(sp, shell.branches)} order={order} saved={sp.saved === "1"} phoneHref={phoneHref}
    can={{ write: !!shell.can.purchaseOrder, invoice: !!shell.can.purchaseInvoice }} letterhead={letterhead} />;
}
