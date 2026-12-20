import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { JournalEditor } from "@/features/accounting/components/JournalEditor";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../../shell-data";
import { currentBranchId, documentBranchId } from "@/lib/branch/current-branch";
import { RouteSkeleton } from "@/components/Loaders";

export default function NewJournalPage({ params, searchParams }: PageProps<"/[companyId]/accounting/journals/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewJournal params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function NewJournal({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.journal) return <NoPermission />;
  const [t, accounts, rate] = await Promise.all([
    getTranslations("accounting"),
    accountingService.listAccounts(companyId),
    accountingService.currentRate(companyId),
  ]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("journals.title")}</Eyebrow>
        <h1 className="mz-h-page">{t("journals.new")}</h1>
      </div>
      {/* R42 (TRD 05): a document's branch field starts on the shell's current branch, with «all branches» on the main one (T7-F fix 2:
          it started on the first branch by code, «KH» before «MAIN», so a rent paid from the main box was refused as another branch's box) */}
      <JournalEditor companyId={companyId} accounts={accounts} branches={shell.branches.filter((b) => b.isActive)} rate={rate}
        defaultBranchId={documentBranchId(currentBranchId(sp, shell.branches), shell.branches)} />
    </div>
  );
}
