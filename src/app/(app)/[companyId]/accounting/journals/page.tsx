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
import { BranchEmpty, BranchNote } from "@/components/BranchNote";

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
  const branch = currentBranchId(sp, shell.branches);
  const [t, rows] = await Promise.all([getTranslations("accounting"), accountingService.listJournals(companyId, branch)]);
  const scope = branchScope(shell, sp, `/${companyId}/accounting/journals`);
  return (
    <div className="mz-stack mz-stack--lg">
      <div className="mz-row" style={{ justifyContent: "space-between" }}>
        <div>
          <Eyebrow>{t("eyebrow")}</Eyebrow>
          <h1 className="mz-h-page">{t("journals.title")}</h1>
        </div>
        <Button variant="primary" href={hrefWithBranch(`/${companyId}/accounting/journals/new`, branch)}>{t("journals.new")}</Button>
      </div>
      {/* an entry of another branch with a line on this one is here too */}
      <BranchNote scope={scope} />
      <JournalList companyId={companyId} branch={branch} rows={rows} empty={scope ? <BranchEmpty scope={scope}>{null}</BranchEmpty> : undefined} />
    </div>
  );
}
