import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PartyImport } from "@/features/purchases/components/PartyImport";
import { purchaseShell } from "../../purchases-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function ImportSuppliersPage({ params, searchParams }: PageProps<"/[companyId]/purchases/suppliers/import">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <ImportSuppliers params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function ImportSuppliers({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.suppliersManage, false);
  if (refusal || !shell) return refusal;
  const t = await getTranslations("purchases.import");
  return (
    <Stack gap="lg">
      <PageHeader title={t("title.suppliers")} />
      <PartyImport companyId={companyId} kind="suppliers" listHref={hrefWithBranch(`/${companyId}/purchases/suppliers`, currentBranchId(sp, shell.branches))} />
    </Stack>
  );
}
