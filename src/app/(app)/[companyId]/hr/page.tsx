import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { hrSections } from "@/lib/nav/sections";
import { hrShell } from "./hr-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function HrPage({ params, searchParams }: PageProps<"/[companyId]/hr">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Hr params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** The HR hub (T005 Task 12): its sections as cards. The branch manager sees «حضور اليوم» alone (carry 3). */
async function Hr({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, () => true, "employees");
  if (refusal || !shell) return refusal;
  const [t, tAll] = await Promise.all([getTranslations("hr"), getTranslations()]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {hrSections(companyId, shell.can).map((s) => <NavCard key={s.key} href={hrefWithBranch(s.href, currentBranchId(sp, shell.branches))} icon={s.icon} title={tAll(s.label)} description={tAll(s.desc)} />)}
      </NavCardGrid>
    </Stack>
  );
}
