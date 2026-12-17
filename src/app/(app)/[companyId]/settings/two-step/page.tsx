import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { TwoStepSettingsLazy } from "@/features/platform/components/TwoStepSettingsLazy";
import { canOpenSettingsHub } from "@/lib/nav/sections";
import { getShell } from "../../shell-data";

// T005 Task 13b: «التحقق بخطوتين», the signed-in member's OWN setting (any active member; nothing of the company is read or changed).
// Optional for members; mandatory for platform admins (their /admin page sends them to /two-step).
export default function TwoStepSettingsPage({ params }: PageProps<"/[companyId]/settings/two-step">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <TwoStepSettingsBody params={params} />
    </Suspense>
  );
}

async function TwoStepSettingsBody({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell) return <NoPermission />;
  const t = await getTranslations("settings");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={canOpenSettingsHub(shell.can) ? t("eyebrow") : undefined} title={t("twoStep.title")} />
      <TwoStepSettingsLazy fallback={<RouteSkeleton variant="list" />} />
    </Stack>
  );
}
