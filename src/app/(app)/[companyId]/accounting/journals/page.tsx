import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Button } from "@/components/ui/Button";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { JournalList } from "@/features/accounting/components/JournalList";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function JournalsPage({ params }: PageProps<"/[companyId]/accounting/journals">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Journals params={params} />
    </Suspense>
  );
}

async function Journals({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.journal) return <NoPermission />;
  const [t, rows] = await Promise.all([getTranslations("accounting"), accountingService.listJournals(companyId)]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div className="mz-row" style={{ justifyContent: "space-between" }}>
        <div>
          <Eyebrow>{t("eyebrow")}</Eyebrow>
          <h1 className="mz-h-page">{t("journals.title")}</h1>
        </div>
        <Button variant="primary" href={`/${companyId}/accounting/journals/new`}>{t("journals.new")}</Button>
      </div>
      <JournalList companyId={companyId} rows={rows} />
    </div>
  );
}
