import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { CostWho } from "@/features/purchases/components/CostWho";
import { UNALLOCATED_SHOWN, UnallocatedView } from "@/features/purchases/components/UnallocatedView";
import { purchasesService } from "@/features/purchases/service";
import { errorMessage } from "@/lib/actions/error-message";
import { currentBranchId } from "@/lib/branch/current-branch";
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
  const [te, res] = await Promise.all([getTranslations("errors"), purchasesService.unallocated(companyId, { limit: UNALLOCATED_SHOWN, offset, ...(search ? { search } : {}) })]);
  return <UnallocatedView companyId={companyId} branch={currentBranchId(sp, shell.branches)} report={res.ok ? res.data : null} problem={res.ok ? null : errorMessage(te, res) ?? te("UNKNOWN")} search={search} offset={offset}
    opens={{ journals: !!shell.can.journal, vouchers: !!(shell.can.vouchers || shell.can.expense) }} />;
}
