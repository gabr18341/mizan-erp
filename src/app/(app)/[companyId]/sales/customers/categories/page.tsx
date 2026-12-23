import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PartyCategories } from "@/features/parties/components/PartyCategories";
import { partiesService } from "@/features/parties/service";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { getShell } from "../../../shell-data";

export default function CustomerCategoriesPage({ params, searchParams }: PageProps<"/[companyId]/sales/customers/categories">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Categories params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «تصنيفات العملاء» (T009): opened from the list and from the customer's form, with the way back to it; for who manages the customers. */
async function Categories({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.customersManage) return <NoPermission />;
  const [t, rows] = await Promise.all([getTranslations("party.categories"), partiesService.categories(companyId, "customer")]);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title.customer")} intro={t("intro")} />
      <PartyCategories companyId={companyId} kind="customer" rows={rows} back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
