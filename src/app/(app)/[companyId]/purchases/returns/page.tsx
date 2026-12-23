import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { Actions, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ReturnsTable } from "@/features/purchases/components/PurchaseLists";
import { purchasesService } from "@/features/purchases/service";
import { purchaseShell } from "../purchases-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function ReturnsPage({ params, searchParams }: PageProps<"/[companyId]/purchases/returns">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Returns params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** Purchase returns and supplier credit notes; a goods return starts from its invoice (the invoice page's «أرجع بضاعة»). */
async function Returns({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseReturn || c.purchaseInvoice || c.purchaseOrder));
  if (refusal || !shell) return refusal;
  const t = await getTranslations("purchases.returns");
  const branch = currentBranchId(sp, shell.branches);
  const scope = branchScope(shell, sp, `/${companyId}/purchases/returns`);
  const rows = await purchasesService.returns(companyId, { branchId: branch });
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")}
        actions={shell.can.purchaseReturn ? (
          <Actions>
            <Button icon="swap" href={hrefWithBranch(`/${companyId}/purchases/returns/new?kind=goods`, branch)}>{t("newGoods")}</Button>
            <Button icon="percent" href={hrefWithBranch(`/${companyId}/purchases/returns/new`, branch)}>{t("newCredit")}</Button>
          </Actions>
        ) : undefined} />
      <BranchNote scope={scope} />
      <ReturnsTable companyId={companyId} rows={rows} branch={branch} scope={scope} />
    </Stack>
  );
}
