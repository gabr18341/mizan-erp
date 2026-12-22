import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { InvoiceList } from "@/features/sales/components/InvoiceList";
import { salesService } from "@/features/sales/service";
import { posReviewService } from "@/features/pos-review/service";
import { getShell } from "../shell-data";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { posEntry, salesSections } from "@/lib/nav/sections";
import { RouteSkeleton } from "@/components/Loaders";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function SalesPage({ params, searchParams }: PageProps<"/[companyId]/sales">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Sales params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Sales({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, tAll, shell] = await Promise.all([getTranslations("sales"), getTranslations(), getShell(companyId)]);
  const can = shell?.can;
  if (!can || salesSections(companyId, can).length === 0) return <NoPermission />;
  const branch = currentBranchId(sp, shell.branches);
  const scope = branchScope(shell, sp, `/${companyId}/sales`);
  const [recent, issues] = await Promise.all([
    can.salesCreate || can.salesPost ? salesService.invoices(companyId, { limit: 20, branchId: branch }) : [],
    // the POS review card shows how many issues wait, in the shell's current branch like the board's tabs (round 1, m4; RLS: the
    // member's branches when none is chosen)
    can.posSyncResolve ? posReviewService.counts(companyId, branch) : null,
  ]);
  const waiting = issues ? issues.rejected + issues.review : 0;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {salesSections(companyId, can).map((s) => (
          <NavCard key={s.key} href={hrefWithBranch(s.href, branch)} icon={s.icon} title={tAll(s.label)} description={tAll(s.desc)}
            badge={s.key === "posReview" && waiting > 0 ? String(waiting) : undefined} />
        ))}
        {/* the way into the till (nav round N2): a card here for a POS member, its own entry in the side menu */}
        {[posEntry(companyId, can)].filter((p) => p !== null).map((p) => (
          <NavCard key={p.key} href={p.href} icon={p.icon} title={tAll(p.label)} description={tAll(p.desc)} />
        ))}
      </NavCardGrid>
      {can.salesCreate || can.salesPost ? <><BranchNote scope={scope} /><InvoiceList companyId={companyId} rows={recent} branch={branch} scope={scope} /></> : null}
    </Stack>
  );
}
