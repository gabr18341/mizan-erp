import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { partiesService } from "@/features/parties/service";
import { SupplierForm } from "@/features/purchases/components/SupplierForm";
import { countryOptions } from "@/lib/text/countries";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";

export default function NewSupplierPage({ params, searchParams }: PageProps<"/[companyId]/purchases/suppliers/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewSupplier params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function NewSupplier({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.suppliersManage, false);
  if (refusal || !shell) return refusal;
  const [t, locale, categories] = await Promise.all([getTranslations("purchases.suppliers"), getLocale(), partiesService.categories(companyId, "supplier")]);
  return (
    <Stack gap="lg">
      <PageHeader title={t("newTitle")} intro={t("newIntro")} />
      <SupplierForm companyId={companyId} supplier={null} canManage bank={null} categories={categories} countries={countryOptions(locale)} back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
