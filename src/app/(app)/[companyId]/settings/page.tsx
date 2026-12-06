import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import type { IconName } from "@/components/ui/Icon";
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
  const [t, shell] = await Promise.all([getTranslations("settings"), getShell(companyId)]);
  // Links only mirror what the RPCs allow; each page checks again and the database decides.
  const sections = [
    { key: "branches", icon: "store", allowed: shell?.can.settings },
    { key: "members", icon: "users", allowed: shell?.can.members },
    { key: "terminals", icon: "terminal", allowed: shell?.can.terminals },
    // T003 9c: the inventory section (permissions per role, negative stock); read by inventory members, changed by the owner
    { key: "inventory", icon: "box", allowed: shell?.can.settings },
    // the warehouses screen lives in the inventory section (it is also linked there); this is the owner's way to it from the settings
    { key: "warehouses", icon: "warehouse", allowed: shell?.can.settings, href: `/${companyId}/inventory/warehouses` },
  ].filter((s) => s.allowed) as { key: string; icon: IconName; href?: string }[];
  if (sections.length === 0) return <NoPermission />;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} />
      <NavCardGrid label={t("title")}>
        {sections.map(({ key, href, icon }) => (
          <NavCard key={key} href={href ?? `/${companyId}/settings/${key}`} icon={icon} title={t(`${key}.title`)} description={t(`${key}Desc`)} />
        ))}
      </NavCardGrid>
    </Stack>
  );
}
