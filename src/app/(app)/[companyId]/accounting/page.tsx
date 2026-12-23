import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { accountingSections } from "@/lib/nav/sections";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { getShell } from "../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function AccountingPage({ params, searchParams }: PageProps<"/[companyId]/accounting">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Accounting params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Accounting({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, tAll, shell] = await Promise.all([getTranslations("accounting"), getTranslations(), getShell(companyId)]);
  const can = shell?.can;
  // Links only mirror what the RPCs allow; each page checks again and the database decides.
  const sections = shell && can ? accountingSections(companyId, can) : [];
  if (!shell || sections.length === 0) return <NoPermission />;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {sections.map((s) => (
          <NavCard key={s.key} href={hrefWithBranch(s.href, currentBranchId(sp, shell.branches))} icon={s.icon} title={tAll(s.label)} description={tAll(s.desc)} />
        ))}
      </NavCardGrid>
    </Stack>
  );
}
