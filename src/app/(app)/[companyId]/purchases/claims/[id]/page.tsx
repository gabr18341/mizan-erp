import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { ClaimView } from "@/features/purchases/components/ClaimsView";
import { purchasesService } from "@/features/purchases/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { todayIso } from "@/lib/date/dates";
import { purchaseShell } from "../../purchases-ctx";

export default function ClaimPage({ params, searchParams }: PageProps<"/[companyId]/purchases/claims/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Claim params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Claim({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseReturn || c.purchaseInvoice || c.purchaseOrder));
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const [claim, zone, me] = await Promise.all([purchasesService.claim(companyId, id), purchasesService.companyZone(companyId), purchasesService.currentUserId()]);
  if (!claim) notFound();
  return <ClaimView companyId={companyId} userId={me} branch={currentBranchId(sp, shell.branches)} claim={claim} items={Object.fromEntries(claim.lines.map((l) => [l.itemId, l.itemName]))} canAct={!!shell.can.purchaseReturn} today={todayIso(zone)} />;
}
