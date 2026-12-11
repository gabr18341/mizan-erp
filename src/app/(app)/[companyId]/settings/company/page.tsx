import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { CompanySettings } from "@/features/platform/components/CompanySettings";
import { platformService } from "@/features/platform/service";
import { getShell } from "../../shell-data";

/** «إعدادات الشركة» (nav round N4 item 5): WhatsApp texts, scale labels, receipt, logo (Task 6: companySettings reads logo_path and signs a preview). settings.manage changes them (company_update_settings authorises it; review M1). */
export default function CompanySettingsPage({ params }: PageProps<"/[companyId]/settings/company">) {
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
  const [t, stored] = await Promise.all([getTranslations("settings"), platformService.companySettings(companyId)]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("company.title")} intro={t("company.intro")} />
      <CompanySettings companyId={companyId} stored={stored} />
    </Stack>
  );
}
