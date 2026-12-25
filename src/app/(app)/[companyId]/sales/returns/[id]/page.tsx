import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { customerHref, phoneFix } from "@/features/sales/components/customer-links";
import { ReturnView } from "@/features/sales/components/SalesDocuments";
import { salesService } from "@/features/sales/service";
import { canReadReturns } from "@/lib/nav/sections";
import { WithSlips } from "../../../with-slips";
import { getShell } from "../../../shell-data";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function ReturnPage({ params, searchParams }: PageProps<"/[companyId]/sales/returns/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Return params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Return({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell || !canReadReturns(shell.can)) return <NoPermission />;
  if (!z.uuid().safeParse(id).success) notFound();
  const [doc, templates] = await Promise.all([salesService.returnDoc(companyId, id), salesService.whatsappTemplates(companyId)]);
  if (!doc) notFound();
  const here = hrefWithBranch(`/${companyId}/sales/returns/${id}`, currentBranchId(sp, shell.branches));
  const canOpenCustomer = shell.can.customersView || !!shell.can.customersManage;
  return <WithSlips companyId={companyId} sp={sp} sourceId={id} moved><ReturnView branch={currentBranchId(sp, shell.branches)} companyId={companyId} doc={doc} saved={sp.saved === "1"} template={templates.sales_return}
    phoneFix={phoneFix(companyId, { id: doc.customerId, isCash: doc.customerIsCash, phoneIs: doc.customerPhoneIs }, !!shell.can.customersManage, here)}
    customerHref={canOpenCustomer && !doc.customerIsCash ? customerHref(companyId, doc.customerId, { back: here }) : undefined} /></WithSlips>;
}
