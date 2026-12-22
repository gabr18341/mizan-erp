import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { CostWho } from "@/features/purchases/components/CostWho";
import { InvoicesTable } from "@/features/purchases/components/PurchaseLists";
import { purchasesService } from "@/features/purchases/service";
import { purchasesSections } from "@/lib/nav/sections";
import { purchaseShell } from "./purchases-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function PurchasesPage({ params, searchParams }: PageProps<"/[companyId]/purchases">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Purchases params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** The purchases hub (T005 Task 11): its sections as cards, then the latest purchase invoices for a member who reads them. */
async function Purchases({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, () => true, false);
  if (refusal || !shell) return refusal;
  const [t, tAll] = await Promise.all([getTranslations("purchases"), getTranslations()]);
  const can = shell.can;
  const readsInvoices = can.costView && (can.purchaseInvoice || can.purchaseOrder);
  const branch = currentBranchId(sp, shell.branches);
  const scope = branchScope(shell, sp, `/${companyId}/purchases`);
  const recent = readsInvoices ? await purchasesService.invoices(companyId, { limit: 10, branchId: branch }) : [];
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {purchasesSections(companyId, can).map((s) => <NavCard key={s.key} href={hrefWithBranch(s.href, branch)} icon={s.icon} title={tAll(s.label)} description={tAll(s.desc)} />)}
      </NavCardGrid>
      {!can.costView ? <CostWho /> : null}
      {readsInvoices ? <><BranchNote scope={scope} /><InvoicesTable companyId={companyId} rows={recent} branch={branch} scope={scope} /></> : null}
    </Stack>
  );
}
