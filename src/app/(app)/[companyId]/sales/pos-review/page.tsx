import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { Tabs } from "@/components/ui/Tabs";
import { IssueBoard } from "@/features/pos-review/components/IssueBoard";
import { posReviewService } from "@/features/pos-review/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import type { IssueTab } from "@/types/pos-review";
import { getShell } from "../../shell-data";

export default function PosReviewPage({ params, searchParams }: PageProps<"/[companyId]/sales/pos-review">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Board params={params} searchParams={searchParams} />
    </Suspense>
  );
}

const TABS: readonly IssueTab[] = ["rejected", "review", "done"];

/** «مراجعة نقطة البيع» (fix wave 6): the POS sync issues of the member's branches (RLS: pos.sync.resolve), in the shell's current branch. */
async function Board({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, ts, shell] = await Promise.all([getTranslations("sales.posReview"), getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.posSyncResolve) return <NoPermission />;
  const raw = Array.isArray(sp.tab) ? sp.tab[0] : sp.tab;
  const tab: IssueTab = TABS.includes(raw as IssueTab) ? (raw as IssueTab) : "rejected";
  const branchId = currentBranchId(sp, shell.branches);
  const [rows, counts, people] = await Promise.all([
    posReviewService.list(companyId, tab, branchId), posReviewService.counts(companyId, branchId), posReviewService.people(companyId),
  ]);
  const base = `/${companyId}/sales/pos-review`;
  const href = (id: IssueTab) => hrefWithBranch(id === "rejected" ? base : `${base}?tab=${id}`, branchId);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={t("title")} intro={t("intro")} />
      <Tabs label={t("tabsLabel")} active={tab} items={[
        { id: "rejected", label: t("tab.rejected"), href: href("rejected"), count: counts.rejected },
        { id: "review", label: t("tab.review"), href: href("review"), count: counts.review },
        { id: "done", label: t("tab.done"), href: href("done") },
      ]} />
      <IssueBoard companyId={companyId} rows={rows} tab={tab} people={people} branchId={branchId} />
    </Stack>
  );
}
