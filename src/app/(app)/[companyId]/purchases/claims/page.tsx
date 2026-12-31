import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { BranchNote } from "@/components/BranchNote";
import { Stack } from "@/components/ui/layout";
import { Tabs } from "@/components/ui/Tabs";
import { PageHeader } from "@/components/ui/text";
import { ClaimsBySupplier } from "@/features/purchases/components/ClaimsView";
import { purchasesService } from "@/features/purchases/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { branchScope } from "@/lib/branch/list-scope";
import { todayIso } from "@/lib/date/dates";
import { purchaseShell } from "../purchases-ctx";

export default function ClaimsPage({ params, searchParams }: PageProps<"/[companyId]/purchases/claims">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Claims params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «المطالبات» (T013 PR 3): what suppliers were asked for and have not answered, by supplier and age; ?tab=all with those answered and cancelled. The branch is the invoice's. */
async function Claims({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseReturn || c.purchaseInvoice || c.purchaseOrder));
  if (refusal || !shell) return refusal;
  const t = await getTranslations("purchases.claims");
  const tab = sp.tab === "all" ? "all" : "open";
  const branch = currentBranchId(sp, shell.branches);
  const base = `/${companyId}/purchases/claims`;
  const scope = branchScope(shell, sp, base);
  const [list, zone, me] = await Promise.all([purchasesService.claims(companyId, { open: tab === "open", branchId: branch }), purchasesService.companyZone(companyId), purchasesService.currentUserId()]);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      <BranchNote scope={scope} />
      <Tabs label={t("title")} active={tab} items={[{ id: "open", label: t("tabOpen"), href: hrefWithBranch(base, branch) }, { id: "all", label: t("tabAll"), href: hrefWithBranch(`${base}?tab=all`, branch) }]} />
      <ClaimsBySupplier companyId={companyId} branch={branch} {...list} userId={me} today={todayIso(zone)} canAct={!!shell.can.purchaseReturn} scope={scope} />
    </Stack>
  );
}
