import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { attachmentRights } from "@/features/attachments/components/attachments-model";
import { attachmentsService } from "@/features/attachments/service";
import { customerHref, phoneFix } from "@/features/sales/components/customer-links";
import { QuoteView } from "@/features/sales/components/QuoteView";
import { salesService } from "@/features/sales/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { getShell } from "../../../shell-data";

export default function QuotePage({ params, searchParams }: PageProps<"/[companyId]/sales/quotes/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Quote params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Quote({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.salesCreate && !shell?.can.salesPost) return <NoPermission />;
  if (!/^[0-9a-f-]{36}$/i.test(id)) notFound();
  const [quote, today, files] = await Promise.all([salesService.quote(companyId, id), salesService.companyToday(companyId), attachmentsService.list(companyId, "sales_quote", id)]);
  if (!quote) notFound();
  // the WhatsApp hint's «أضف رقم الهاتف» opens the customer's phone and comes back here (as on the invoice)
  const here = hrefWithBranch(`/${companyId}/sales/quotes/${id}`, currentBranchId(sp, shell.branches));
  const canOpenCustomer = shell.can.customersView || !!shell.can.customersManage;
  return <QuoteView companyId={companyId} branch={currentBranchId(sp, shell.branches)} quote={quote} today={today} saved={sp.saved === "1"} canChange={shell.can.salesCreate} canOverridePrice={!!shell.can.priceOverride}
    can={{ salesCreate: shell.can.salesCreate, salesPost: shell.can.salesPost }}
    attachments={{ files, ...attachmentRights({ type: "quote", status: quote.status, mine: false }, { write: shell.can.salesCreate, cancel: shell.can.salesCancel }) }}
    phoneFix={phoneFix(companyId, { id: quote.customerId, isCash: quote.customerIsCash, phoneIs: quote.customerPhoneIs }, !!shell.can.customersManage, here)}
    customerHref={canOpenCustomer && !quote.customerIsCash ? customerHref(companyId, quote.customerId, { back: here }) : undefined} />;
}
