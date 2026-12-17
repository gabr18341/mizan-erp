import { useTranslations } from "next-intl";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ReportFilters } from "@/features/accounting/components/ReportFilters";
import { ReportView } from "@/features/accounting/components/ReportView";
import { isWholeCompany } from "@/features/accounting/components/report-scope";
import type { ReportFilters as Filters, ReportKind } from "@/types/accounting";
import { sampleAccounts, sampleRate } from "./accounting-sample";
import { sampleShell } from "./sample";

function Heading({ kind }: { kind: ReportKind }) {
  const t = useTranslations("accounting.reports");
  return (
    <div>
      <Eyebrow>{t("title")}</Eyebrow>
      <h1 className="mz-h-page">{t(`kinds.${kind}`)}</h1>
      <p className="mz-meta">{t("inSdg")}</p>
    </div>
  );
}

/** A report page with sample data, as the accountant sees it. */
export function ReportPreview({ kind, data, filters, wholeCompany }: {
  kind: ReportKind; data: unknown; filters: Filters; wholeCompany?: boolean;
}) {
  const c = sampleShell.company.id;
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={{ ...sampleShell, role: "accountant" }} rate={sampleRate}>
          <div className="mz-stack mz-stack--lg">
            <Heading kind={kind} />
            <ReportFilters key={(filters.branchIds ?? []).join(",")} kind={kind} companyId={c} filters={filters} branches={sampleShell.branches} accounts={sampleAccounts}
              exportHref="#" />
            <ReportView kind={kind} data={data} companyId={c}
              wholeCompany={wholeCompany ?? isWholeCompany(sampleShell.allBranches, sampleShell.branches, filters.branchIds)}
              branches={sampleShell.branches.map((b) => ({ id: b.id, name: b.nameAr }))} />
          </div>
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}
