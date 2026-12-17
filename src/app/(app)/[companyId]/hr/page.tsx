import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { hrSections } from "@/lib/nav/sections";
import { hrShell } from "./hr-ctx";

export default function HrPage({ params }: PageProps<"/[companyId]/hr">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Hr params={params} />
    </Suspense>
  );
}

/** The HR hub (T005 Task 12): its sections as cards. The branch manager sees «حضور اليوم» alone (carry 3). */
async function Hr({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const { shell, refusal } = await hrShell(companyId, () => true, "employees");
  if (refusal || !shell) return refusal;
  const [t, tAll] = await Promise.all([getTranslations("hr"), getTranslations()]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {hrSections(companyId, shell.can).map((s) => <NavCard key={s.key} href={s.href} icon={s.icon} title={tAll(s.label)} description={tAll(s.desc)} />)}
      </NavCardGrid>
    </Stack>
  );
}
