import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Button } from "@/components/ui/Button";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { JournalList } from "@/features/accounting/components/JournalList";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { branchScope } from "@/lib/branch/list-scope";
import { Alert } from "@/components/ui/Alert";

export default function JournalsPage({ params, searchParams }: PageProps<"/[companyId]/accounting/journals">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Journals params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Journals({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.journal) return <NoPermission />;
  const [t, rows] = await Promise.all([getTranslations("accounting"), accountingService.listJournals(companyId)]);
  const scope = branchScope(shell, sp, `/${companyId}/accounting/journals`);
  return (
    <div className="mz-stack mz-stack--lg">
      <div className="mz-row" style={{ justifyContent: "space-between" }}>
        <div>
          <Eyebrow>{t("eyebrow")}</Eyebrow>
          <h1 className="mz-h-page">{t("journals.title")}</h1>
        </div>
        <Button variant="primary" href={hrefWithBranch(`/${companyId}/accounting/journals/new`, currentBranchId(sp, shell.branches))}>{t("journals.new")}</Button>
      </div>
      {/* not narrowed: an entry may have lines in several branches, and finding those of one is an RPC's work. The page says so */}
      {scope ? <Alert tone="info"><span data-testid="journals-whole">{t(`journals.whole.${scope.every}`)}</span></Alert> : null}
      <JournalList companyId={companyId} branch={currentBranchId(sp, shell.branches)} rows={rows} />
    </div>
  );
}
