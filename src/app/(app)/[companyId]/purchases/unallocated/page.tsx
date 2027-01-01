import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { CostWho } from "@/features/purchases/components/CostWho";
import { NewExpenseButton } from "@/features/purchases/components/NewExpenseButton";
import { UNALLOCATED_SHOWN, UnallocatedView } from "@/features/purchases/components/UnallocatedView";
import { purchasesService } from "@/features/purchases/service";
import { errorMessage } from "@/lib/actions/error-message";
import { currentBranchId, documentBranchId } from "@/lib/branch/current-branch";
import { readsUnallocated } from "@/lib/nav/sections";
import { getShell } from "../../shell-data";

export default function UnallocatedPage({ params, searchParams }: PageProps<"/[companyId]/purchases/unallocated">) {
  return <Suspense fallback={<RouteSkeleton variant="list" />}><Unallocated params={params} searchParams={searchParams} /></Suspense>;
}

/** «مصاريف استيراد غير موزعة» (T013 PR 4a): of every branch he may reach, whichever one the shell stands on: the year is closed for all of them. */
async function Unallocated({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell || !(shell.can.purchaseInvoice || shell.can.periods)) return <NoPermission />;
  if (!readsUnallocated(shell.can)) return <CostWho />;
  const search = typeof sp.q === "string" ? sp.q.trim().slice(0, 100) : "";
  const offset = typeof sp.offset === "string" && /^\d{1,6}$/.test(sp.offset) ? Number(sp.offset) : 0;
  const at = documentBranchId(currentBranchId(sp, shell.branches), shell.branches);
  const [te, me, res] = await Promise.all([getTranslations("errors"), purchasesService.currentUserId(), purchasesService.unallocated(companyId, { limit: UNALLOCATED_SHOWN, offset, ...(search ? { search } : {}) })]);
  return <UnallocatedView companyId={companyId} branch={currentBranchId(sp, shell.branches)} report={res.ok ? res.data : null} problem={res.ok ? null : errorMessage(te, res) ?? te("UNKNOWN")} search={search} offset={offset}
    opens={{ journals: !!shell.can.journal, vouchers: !!(shell.can.vouchers || shell.can.expense), bills: !!(shell.can.purchaseInvoice || shell.can.purchaseOrder) }}
    add={shell.can.purchaseInvoice && at ? <NewExpenseButton companyId={companyId} branchId={at} userId={me} may={{ pay: !!shell.can.expense, rate: !!shell.can.purchaseRate }} /> : null} />;
}
