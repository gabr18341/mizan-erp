import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { CompanyProfile } from "@/features/platform/components/CompanyProfile";
import { platformService } from "@/features/platform/service";
import { getShell } from "../../shell-data";

/** «بيانات الشركة» (Mizan missing fields M3): the legal identity printed on the documents. settings.manage changes it (company_profile_update authorises it). */
export default function CompanyProfilePage({ params }: PageProps<"/[companyId]/settings/company-profile">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.settings) return <NoPermission />;
  const [t, stored] = await Promise.all([getTranslations("settings"), platformService.companyProfile(companyId)]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("companyProfile.title")} />
      <CompanyProfile companyId={companyId} stored={stored.profile} taxEnabled={stored.taxEnabled} />
    </Stack>
  );
}
