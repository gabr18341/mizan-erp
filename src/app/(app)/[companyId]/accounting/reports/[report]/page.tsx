import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import { paperCurrency } from "@/lib/print/money";
import { reportScope } from "@/components/print-scope";
import { ReportError, ReportView } from "@/features/accounting/components/ReportView";
import { ReportFilters } from "@/features/accounting/components/ReportFilters";
import { isWholeCompany } from "@/features/accounting/components/report-scope";
import { filtersFromSearch } from "@/features/accounting/schemas";
import { accountingService } from "@/features/accounting/service";
import { errorMessage } from "@/lib/actions/error-message";
import { isReportKind } from "@/types/accounting";
import type { LedgerReport } from "@/types/accounting";
import { getShell } from "../../../shell-data";
import { companyLetterhead } from "../../../print-letterhead";
import { RouteSkeleton } from "@/components/Loaders";

export default function ReportPage({ params, searchParams }: PageProps<"/[companyId]/accounting/reports/[report]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="report" />}>
      <Report params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** Rebuilds a query string from the page's search params (export link, ledger paging). */
function query(sp: Record<string, string | string[] | undefined>, extra: Record<string, string> = {}, drop: string[] = []) {
  const q = new URLSearchParams();
  for (const [k, v] of Object.entries(sp)) {
    if (drop.includes(k) || v === undefined) continue;
    for (const x of Array.isArray(v) ? v : [v]) if (x !== "") q.append(k, x);
  }
  for (const [k, v] of Object.entries(extra)) q.set(k, v);
  return q.toString();
}

async function Report({ params, searchParams }: {
  params: Promise<{ companyId: string; report: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const [{ companyId, report }, sp] = await Promise.all([params, searchParams]);
  if (!isReportKind(report)) notFound();
  const shell = await getShell(companyId);
  if (!shell?.can.reports) return <NoPermission />;
  const filters = filtersFromSearch(sp);
  const needsAccount = report === "general-ledger" && !filters.accountId;
  const [t, te, tPrint, locale, accounts, res, letterhead] = await Promise.all([
    getTranslations("accounting"),
    getTranslations("errors"),
    getTranslations("printDoc"),
    getLocale(),
    report === "general-ledger" ? accountingService.listAccounts(companyId) : Promise.resolve([]),
    needsAccount ? Promise.resolve(null) : accountingService.report(report, companyId, filters),
    companyLetterhead(companyId),
  ]);
  const branchNames = shell.branches.map((b) => ({ id: b.id, name: locale === "en" && b.nameEn ? b.nameEn : b.nameAr }));
  const wholeCompany = isWholeCompany(shell.allBranches, shell.branches, filters.branchIds);
  const exportHref = `/api/accounting/reports/${report}?${query(sp, { company: companyId, format: "csv" }, ["after_date", "after_number", "after_line"])}`;
  let nextHref: string | null = null;
  if (res?.ok && report === "general-ledger") {
    const next = (res.data as unknown as LedgerReport).next;
    if (next) {
      nextHref = `/${companyId}/accounting/reports/general-ledger?${query(sp, {
        after_date: next.entry_date, after_number: next.number, after_line: String(next.line_no),
      })}`;
    }
  }
  // unified printing: what the printed report covers, under the letterhead; the days are the answer's own, so a report opened without dates still
  // names them. A ledger longer than one page says that this paper is a part of it.
  const answer = (res?.ok ? res.data : null) as { from?: string; to?: string; as_of?: string } | null;
  const printed = await reportScope({ shell, branchIds: filters.branchIds, asOf: answer ? answer.as_of : filters.asOf, from: answer ? answer.from : filters.from, to: answer ? answer.to : filters.to,
    extra: [...(filters.level ? [{ term: t("reports.level"), value: <bdi dir="ltr">{filters.level}</bdi> }] : []), { term: tPrint("currency"), value: <bdi dir="ltr">{paperCurrency("SDG", locale === "en")}</bdi> }],
    part: nextHref !== null || typeof sp.after_date === "string" });
  // R44: keyed on the branch filter, so a branch chosen in the shell (?branch=) is what the form shows and «اعرض» keeps
  return (
    <div className="mz-stack mz-stack--lg">
      <div className="mz-no-print">
        <Eyebrow>{t("reports.title")}</Eyebrow>
        <h1 className="mz-h-page">{t(`reports.kinds.${report}`)}</h1>
        <p className="mz-meta">{t("reports.inSdg")}</p>
      </div>
      <ReportFilters key={(filters.branchIds ?? []).join(",")} kind={report} companyId={companyId} filters={filters} branches={shell.branches} accounts={accounts}
        exportHref={exportHref} />
      {needsAccount ? <p className="mz-body">{t("reports.chooseAccount")}</p> : null}
      {res && !res.ok ? <ReportError text={errorMessage(te, res) ?? te(res.code)} /> : null}
      {res?.ok ? (
        <ReportView kind={report} data={res.data} companyId={companyId} nextHref={nextHref} branches={branchNames}
          wholeCompany={wholeCompany} />
      ) : null}
      <PrintReportHeader {...letterhead} title={t(`reports.kinds.${report}`)} scope={printed} />
    </div>
  );
}
