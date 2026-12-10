import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { canOpenSettingsHub, settingsSections } from "@/lib/nav/sections";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { getShell } from "../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function SettingsPage({ params }: PageProps<"/[companyId]/settings">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Settings params={params} />
    </Suspense>
  );
}

async function Settings({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, tAll, shell] = await Promise.all([getTranslations("settings"), getTranslations(), getShell(companyId)]);
  // Links only mirror what the RPCs allow; each page checks again and the database decides.
  // The hub is for members with a company setting; a cashier's own POS PIN is its own menu entry, not a way into the hub.
  if (!shell || !canOpenSettingsHub(shell.can)) return <NoPermission />;
  const sections = settingsSections(companyId, shell.can);
  if (sections.length === 0) return <NoPermission />;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} />
      <NavCardGrid label={t("title")}>
        {sections.map((s) => (
          <NavCard key={s.key} href={s.href} icon={s.icon} title={tAll(s.label)} description={tAll(s.desc)} />
        ))}
      </NavCardGrid>
    </Stack>
  );
}
