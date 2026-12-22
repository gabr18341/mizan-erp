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
  const rows = await purchasesService.returns(companyId);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")}
        actions={shell.can.purchaseReturn ? (
          <Actions>
            <Button icon="swap" href={hrefWithBranch(`/${companyId}/purchases/returns/new?kind=goods`, currentBranchId(sp, shell.branches))}>{t("newGoods")}</Button>
            <Button icon="percent" href={hrefWithBranch(`/${companyId}/purchases/returns/new`, currentBranchId(sp, shell.branches))}>{t("newCredit")}</Button>
          </Actions>
        ) : undefined} />
      <ReturnsTable companyId={companyId} rows={rows} branch={currentBranchId(sp, shell.branches)} />
    </Stack>
  );
}
