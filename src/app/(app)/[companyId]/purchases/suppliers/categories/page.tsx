import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PartyCategories } from "@/features/parties/components/PartyCategories";
import { partiesService } from "@/features/parties/service";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";

export default function SupplierCategoriesPage({ params, searchParams }: PageProps<"/[companyId]/purchases/suppliers/categories">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Categories params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «تصنيفات الموردين» (T009): opened from the list and from the supplier's form, with the way back to it; for who manages the suppliers. */
async function Categories({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.suppliersManage, false);
  if (refusal || !shell) return refusal;
  const [t, rows] = await Promise.all([getTranslations("party.categories"), partiesService.categories(companyId, "supplier")]);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title.supplier")} intro={t("intro")} />
      <PartyCategories companyId={companyId} kind="supplier" rows={rows} back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
