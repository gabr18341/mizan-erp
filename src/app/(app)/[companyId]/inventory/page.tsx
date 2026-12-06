import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { getShell } from "../shell-data";
import { inventorySections } from "@/lib/nav/sections";
import { RouteSkeleton } from "@/components/Loaders";

export default function InventoryPage({ params, searchParams }: PageProps<"/[companyId]/inventory">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Inventory params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Inventory({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, tAll, shell] = await Promise.all([getTranslations("inventory"), getTranslations(), getShell(companyId)]);
  // Links only mirror what the RPCs allow; each page checks again and the database decides.
  if (!shell?.can.inventory) return <NoPermission />;
  const sections = inventorySections(companyId, shell.can);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {sections.map((s) => (
          <NavCard key={s.key} icon={s.icon} title={tAll(s.label)} description={tAll(s.desc)} href={hrefWithBranch(s.href, currentBranchId(sp, shell.branches))} />
        ))}
      </NavCardGrid>
    </Stack>
  );
}
