import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { JournalEditor } from "@/features/accounting/components/JournalEditor";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function NewJournalPage({ params }: PageProps<"/[companyId]/accounting/journals/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewJournal params={params} />
    </Suspense>
  );
}

async function NewJournal({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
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
      <JournalEditor companyId={companyId} accounts={accounts} branches={shell.branches.filter((b) => b.isActive)} rate={rate} />
    </div>
  );
}
