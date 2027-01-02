import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { attachmentRights } from "@/features/attachments/components/attachments-model";
import { attachmentsService } from "@/features/attachments/service";
import { PurchaseInvoiceView } from "@/features/purchases/components/PurchaseInvoiceView";
import { purchasesService } from "@/features/purchases/service";
import { todayIso } from "@/lib/date/dates";
import { salesService } from "@/features/sales/service";
import { WithSlips } from "../../../with-slips";
import { purchaseShell } from "../../purchases-ctx";
import { companyLetterhead } from "../../../print-letterhead";
import { currentBranchId } from "@/lib/branch/current-branch";

export default function InvoicePage({ params, searchParams }: PageProps<"/[companyId]/purchases/invoices/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Invoice params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Invoice({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseInvoice || c.purchaseOrder));
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const [inv, usdRate, zone, files, me] = await Promise.all([purchasesService.invoice(companyId, id), salesService.usdRate(companyId),
    purchasesService.companyZone(companyId), attachmentsService.list(companyId, "purchase_invoice", id), attachmentsService.currentUserId()]);
  if (!inv) notFound();
  const later = inv.receiptMode === "later" && inv.status !== "draft";
  const claimable = later && inv.status === "posted" && !!inv.importOf?.isImport && !!shell.can.purchaseReturn && inv.lines.some((l) => (l.receipt?.open ?? 0) > 0);
  const [letterhead, owed, claims, distributions, basis] = await Promise.all([companyLetterhead(companyId, { branchId: inv.branchId }), purchasesService.invoiceOpen(companyId, inv),
    later ? purchasesService.invoiceClaims(companyId, id) : null, later ? purchasesService.distributions(companyId, id) : [], claimable ? purchasesService.claimBasis(companyId, inv) : null]);
  const c = shell.can;
  return <WithSlips companyId={companyId} sp={sp} sourceId={inv.id} moved={inv.status !== "draft"}><PurchaseInvoiceView companyId={companyId} branch={currentBranchId(sp, shell.branches)} inv={inv} owed={owed} claims={claims?.rows} claimBasis={basis} distributions={distributions} opens={{ journals: !!c.journal, vouchers: !!(c.vouchers || c.expense), bills: true }} may={{ pay: !!c.expense, rate: !!c.purchaseRate }} userId={me} usdRate={usdRate} today={todayIso(zone)} letterhead={letterhead}
    attachments={{ files, ...attachmentRights({ type: "purchase", status: inv.status, mine: !!me && inv.createdBy === me }, { write: !!(c.purchaseInvoice || c.purchaseOrder), cancel: !!c.purchaseInvoice }) }}
    can={{ post: !!c.purchaseInvoice, cancel: !!c.purchaseInvoice || (inv.status === "draft" && !!c.purchaseOrder), prices: c.pricesManage, items: c.itemsManage,
      returns: !!c.purchaseReturn, pay: !!c.purchasePayment, receive: !!c.goodsReceiptPost }} /></WithSlips>;
}
