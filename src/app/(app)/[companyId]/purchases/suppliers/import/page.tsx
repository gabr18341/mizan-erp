import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PartyImport } from "@/features/purchases/components/PartyImport";
import { purchaseShell } from "../../purchases-ctx";

export default function ImportSuppliersPage({ params }: PageProps<"/[companyId]/purchases/suppliers/import">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <ImportSuppliers params={params} />
    </Suspense>
  );
}

async function ImportSuppliers({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.suppliersManage, false);
  if (refusal || !shell) return refusal;
  const t = await getTranslations("purchases.import");
  return (
    <Stack gap="lg">
      <PageHeader title={t("title.suppliers")} />
      <PartyImport companyId={companyId} kind="suppliers" listHref={`/${companyId}/purchases/suppliers`} />
    </Stack>
  );
}
