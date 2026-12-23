import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PaymentsTable } from "@/features/purchases/components/PurchaseLists";
import { purchasesService } from "@/features/purchases/service";
import { purchaseShell } from "../purchases-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function PaymentsPage({ params, searchParams }: PageProps<"/[companyId]/purchases/payments">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Payments params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Payments({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.purchasePayment);
  if (refusal || !shell) return refusal;
  const t = await getTranslations("purchases.payments");
  const branch = currentBranchId(sp, shell.branches);
  const scope = branchScope(shell, sp, `/${companyId}/purchases/payments`);
  const rows = await purchasesService.payments(companyId, { branchId: branch });
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} actions={<Button variant="primary" icon="cash" href={hrefWithBranch(`/${companyId}/purchases/payments/new`, branch)}>{t("new")}</Button>} />
      <BranchNote scope={scope} />
      <PaymentsTable companyId={companyId} rows={rows} branch={branch} scope={scope} />
    </Stack>
  );
}
