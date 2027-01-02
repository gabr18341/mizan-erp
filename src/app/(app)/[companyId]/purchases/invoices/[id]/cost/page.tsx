import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { PageState } from "@/components/ui/Alert";
import { CostSheet } from "@/features/purchases/components/CostSheet";
import { purchasesService } from "@/features/purchases/service";
import { errorMessage } from "@/lib/actions/error-message";
import { currentBranchId } from "@/lib/branch/current-branch";
import { readsUnallocated } from "@/lib/nav/sections";
import { companyLetterhead } from "../../../../print-letterhead";
import { purchaseShell } from "../../../purchases-ctx";

export default function CostPage({ params, searchParams }: PageProps<"/[companyId]/purchases/invoices/[id]/cost">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Cost params={params} searchParams={searchParams} /></Suspense>;
}

/** «تكلفة الشحنة» of a posted purchase received later (T013 PR 5b): who reads purchase invoices and sees costs. One of another branch is as one that is not there. */
async function Cost({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseInvoice || c.purchaseOrder));
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const res = await purchasesService.importCosts(companyId, id);
  if (!res.ok) {
    if (res.code === "NOT_FOUND") notFound();
    const code = (res.detail as { errors?: { code?: string }[] } | undefined)?.errors?.[0]?.code;
    const [tc, te] = await Promise.all([getTranslations("purchases.claims.errors"), getTranslations("errors")]);
    return <PageState tone="error">{code === "not_posted" ? tc("invoice_id.not_posted") : code === "not_later" ? tc("invoice_id.not_later") : errorMessage(te, res) ?? te("UNKNOWN")}</PageState>;
  }
  return <CostSheet companyId={companyId} branch={currentBranchId(sp, shell.branches)} costs={res.data} letterhead={await companyLetterhead(companyId, { branchId: res.data.invoice.branchId })} unallocated={readsUnallocated(shell.can)} />;
}
