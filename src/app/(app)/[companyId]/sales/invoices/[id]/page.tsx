import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { attachmentRights } from "@/features/attachments/components/attachments-model";
import { attachmentsService } from "@/features/attachments/service";
import { CountedAfterSale } from "@/features/sales/components/CountedAfterSale";
import { InvoiceView } from "@/features/sales/components/InvoiceView";
import { salesService } from "@/features/sales/service";
import { posReviewService } from "@/features/pos-review/service";
import { WithSlips } from "../../../with-slips";
import { getShell } from "../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { customerHref, phoneFix } from "@/features/sales/components/customer-links";
import { canOpenStock } from "@/lib/nav/sections";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function InvoicePage({ params, searchParams }: PageProps<"/[companyId]/sales/invoices/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Invoice params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Invoice({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.salesCreate && !shell?.can.salesPost && !shell?.can.customersView) return <NoPermission />;
  const [inv, templates, files] = await Promise.all([salesService.invoice(companyId, id), salesService.whatsappTemplates(companyId), attachmentsService.list(companyId, "sales_invoice", id)]);
  if (!inv) notFound();
  // a till sale waiting for a manager: a link to its open review (fix wave 6; read only by holders of pos.sync.resolve)
  const reviewId = inv.origin === "pos" && shell.can.posSyncResolve ? await posReviewService.openReviewOf(companyId, inv.id) : null;
  // «ألغِ الفاتورة» (T014-4): what stands against it, read only for who may cancel; a till's sale is undone by a return
  const mayCancel = shell.can.salesCancel && inv.status === "posted";
  const [facts, counted] = mayCancel && inv.origin !== "pos" ? await Promise.all([salesService.cancelFacts(companyId, inv.id), salesService.countsAfterSale(companyId, inv)]) : [null, []];
  const branch = currentBranchId(sp, shell.branches);
  // the WhatsApp hint's «أضف رقم الهاتف» opens the customer's phone and comes back here (nav round N1)
  const here = hrefWithBranch(`/${companyId}/sales/invoices/${id}`, currentBranchId(sp, shell.branches));
  const canOpenCustomer = shell.can.customersView || !!shell.can.customersManage;
  return <WithSlips companyId={companyId} sp={sp} sourceId={inv.id} moved={inv.status !== "draft"}><InvoiceView branch={currentBranchId(sp, shell.branches)} template={templates.invoice} companyId={companyId} inv={inv} canDeliver={!!shell.can.deliveryPost} canReturn={shell.can.returnPost}
    cancel={mayCancel ? { returned: facts?.returned ?? null, canCancelReceipt: shell.can.vouchers,
      warning: counted.length ? <CountedAfterSale counts={counted} hrefOf={canOpenStock(shell.can, "counts") ? (k) => hrefWithBranch(`/${companyId}/inventory/counts/${k}`, branch) : null} /> : undefined } : undefined}
    journalHref={shell.can.journal ? (e) => hrefWithBranch(`/${companyId}/accounting/journals/${e}`, branch) : undefined}
    attachments={{ files, ...attachmentRights({ type: "sales", status: inv.status, mine: !!inv.mine }, { write: shell.can.salesCreate, cancel: shell.can.salesCancel }) }}
    reviewHref={reviewId ? hrefWithBranch(`/${companyId}/sales/pos-review/${reviewId}`, currentBranchId(sp, shell.branches)) : undefined}
    phoneFix={phoneFix(companyId, { id: inv.customerId, isCash: inv.customerIsCash, phoneIs: inv.customerPhoneIs }, !!shell.can.customersManage, here)}
    customerHref={canOpenCustomer && !inv.customerIsCash ? customerHref(companyId, inv.customerId, { back: here }) : undefined} /></WithSlips>;
}
