import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { ReturnView } from "@/features/purchases/components/ReturnView";
import { purchasesService } from "@/features/purchases/service";
import { WithSlips } from "../../../with-slips";
import { purchaseShell } from "../../purchases-ctx";
import { companyLetterhead } from "../../../print-letterhead";
import { currentBranchId } from "@/lib/branch/current-branch";

export default function ReturnPage({ params, searchParams }: PageProps<"/[companyId]/purchases/returns/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Return params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Return({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseReturn || c.purchaseInvoice || c.purchaseOrder));
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const doc = await purchasesService.returnDoc(companyId, id);
  if (!doc) notFound();
  const letterhead = await companyLetterhead(companyId, { branchId: doc.branchId });
  return <WithSlips companyId={companyId} sp={sp} sourceId={id} moved><ReturnView companyId={companyId} branch={currentBranchId(sp, shell.branches)} doc={doc} saved={sp.saved === "1"} letterhead={letterhead} /></WithSlips>;
}
