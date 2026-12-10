import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PosPinSettings } from "@/features/pos/components/PosPinSettings";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { canOpenSettingsHub } from "@/lib/nav/sections";

// The signed-in member's OWN offline POS PIN (fix wave 3 round 1, I-3): set here, in the member's account, never on the shared till.
export default function PosPinPage({ params }: PageProps<"/[companyId]/settings/pos-pin">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <PosPin params={params} />
    </Suspense>
  );
}

async function PosPin({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.posUse) return <NoPermission />;
  const t = await getTranslations("settings");
  return (
    <Stack gap="lg">
      {/* «الإعدادات» only for a member who can open the Settings hub; a cashier reaches this page from its own menu entry */}
      <PageHeader eyebrow={canOpenSettingsHub(shell.can) ? t("eyebrow") : undefined} title={t("posPin.title")} />
      <PosPinSettings companyId={companyId} />
    </Stack>
  );
}
