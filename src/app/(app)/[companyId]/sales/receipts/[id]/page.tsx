import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { customerHref, phoneFix } from "@/features/sales/components/customer-links";
import { ReceiptView } from "@/features/sales/components/SalesDocuments";
import { salesService } from "@/features/sales/service";
import { canReadReceipts } from "@/lib/nav/sections";
import { getShell } from "../../../shell-data";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function ReceiptPage({ params, searchParams }: PageProps<"/[companyId]/sales/receipts/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Receipt params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Receipt({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell || !canReadReceipts(shell.can)) return <NoPermission />;
  if (!z.uuid().safeParse(id).success) notFound();
  const [doc, templates] = await Promise.all([salesService.receipt(companyId, id), salesService.whatsappTemplates(companyId)]);
  if (!doc) notFound();
  const here = hrefWithBranch(`/${companyId}/sales/receipts/${id}`, currentBranchId(sp, shell.branches));
  const canOpenCustomer = shell.can.customersView || !!shell.can.customersManage;
  return <ReceiptView branch={currentBranchId(sp, shell.branches)} companyId={companyId} doc={doc} saved={sp.saved === "1"} template={templates.customer_receipt}
    phoneFix={phoneFix(companyId, { id: doc.customerId, isCash: false, phoneIs: doc.customerPhoneIs }, !!shell.can.customersManage, here)}
    customerHref={canOpenCustomer ? customerHref(companyId, doc.customerId, { back: here }) : undefined} />;
}
