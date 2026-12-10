import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { accountingSections } from "@/lib/nav/sections";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { getShell } from "../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function AccountingPage({ params }: PageProps<"/[companyId]/accounting">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Accounting params={params} />
    </Suspense>
  );
}

async function Accounting({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, tAll, shell] = await Promise.all([getTranslations("accounting"), getTranslations(), getShell(companyId)]);
  const can = shell?.can;
  // Links only mirror what the RPCs allow; each page checks again and the database decides.
  const sections = can ? accountingSections(companyId, can) : [];
  if (sections.length === 0) return <NoPermission />;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {sections.map((s) => (
          <NavCard key={s.key} href={s.href} icon={s.icon} title={tAll(s.label)} description={tAll(s.desc)} />
        ))}
      </NavCardGrid>
    </Stack>
  );
}
