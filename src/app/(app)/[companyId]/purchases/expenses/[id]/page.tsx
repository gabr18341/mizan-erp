import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { BillView } from "@/features/purchases/components/BillView";
import { purchasesService } from "@/features/purchases/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { purchaseShell } from "../../purchases-ctx";

export default function BillPage({ params, searchParams }: PageProps<"/[companyId]/purchases/expenses/[id]">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Bill params={params} searchParams={searchParams} /></Suspense>;
}

/** A supplier's bill for a service of an import (T013 PR 4b): who reads purchase invoices and sees costs (the invoices' own rule). */
async function Bill({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseInvoice || c.purchaseOrder));
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const bill = await purchasesService.expenseBill(companyId, id);
  if (!bill) notFound();
  const [owed, spread, me] = await Promise.all([purchasesService.billOpen(companyId, bill), bill.status === "posted" ? purchasesService.entryDistributions(companyId, bill.entryId) : null, purchasesService.currentUserId()]);
  const c = shell.can;
  return <BillView companyId={companyId} branch={currentBranchId(sp, shell.branches)} bill={bill} owed={owed} spread={spread} userId={me} can={{ post: !!c.purchaseInvoice, pay: !!c.purchasePayment, payments: !!c.purchasePayment, journals: !!c.journal }} />;
}
