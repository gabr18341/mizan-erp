import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { Button } from "@/components/ui/Button";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import { reportScope } from "@/components/print-scope";
import { companyLetterhead } from "../../print-letterhead";
import { PageHeader } from "@/components/ui/text";
import { errorMessage } from "@/lib/actions/error-message";
import { filterPeriod } from "@/lib/inventory/reports";
import { RangeFilter } from "@/features/sales/components/RangeFilter";
import { REPORT_TABS, SalesReports } from "@/features/sales/components/SalesReports";
import { partiesService } from "@/features/parties/service";
import { salesService } from "@/features/sales/service";
import type { PartyCategory } from "@/types/party";
import type { SummaryGroup } from "@/types/sales";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function SalesReportsPage({ params, searchParams }: PageProps<"/[companyId]/sales/reports">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="report" />}>
      <Reports params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Reports({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, te, tPrint, shell] = await Promise.all([getTranslations("sales.reports"), getTranslations("exports"), getTranslations("printDoc"), getShell(companyId)]);
  if (!shell?.can.salesPost && !shell?.can.reports) return <NoPermission />;
  const profitAllowed = Boolean(shell.can.reports && shell.can.costView);
  const group = REPORT_TABS.find((g) => g === sp.group) ?? "day";
  const branch = currentBranchId(sp, shell.branches); // R42: the shell's current branch narrows the report; none = the member's scope
  const period = filterPeriod(sp);
  const range = { from: period.from, to: period.to, ...(branch ? { branchIds: [branch] } : {}) };
  // T009: the sales by customer may show one category of customers
  const byCustomer = group === "customer", category = byCustomer ? z.uuid().safeParse(sp.category).data : undefined;
  const categories = byCustomer ? await partiesService.categories(companyId, "customer") : [];
  const [summary, profit, letterhead] = await Promise.all([
    period.blocked || group === "profit" ? null : salesService.salesSummary(companyId, group as SummaryGroup, range, category),
    !period.blocked && group === "profit" && profitAllowed ? salesService.itemProfitability(companyId, range) : null,
    companyLetterhead(companyId),
  ]);
  const base = `/${companyId}/sales/reports`;
  const scope = branchScope(shell, sp, base);
  const carried = new URLSearchParams({ ...period.params, ...(branch ? { branch } : {}) }).toString(), query = carried && `&${carried}`;
  const [tc, locale] = await Promise.all([getTranslations("sales.customers"), getLocale()]);
  const nameOf = (g: PartyCategory) => (locale === "en" && g.nameEn ? g.nameEn : g.nameAr);
  const chosen = categories.find((g) => g.id === category);
  const answer = summary?.ok ? summary.data : profit?.ok ? profit.data : null;
  // as the inventory reports: a refused date is said at its field; a period back to front, or one the database refuses, in the errors' own sentence
  const terr = await getTranslations("errors");
  const refused = [summary, profit].find((r) => r && !r.ok);
  const problem = period.inverted ? terr("form.from.after_to") : refused && !refused.ok && refused.code === "VALIDATION_FAILED" ? errorMessage(terr, refused) : null;
  const printed = await reportScope({ shell, branchIds: range.branchIds, from: answer?.from ?? range.from, to: answer?.to ?? range.to, part: !!answer?.truncated });
  return (
    <Stack gap="lg">
      <PageHeader noPrint title={t("title")}
        actions={(
          <Actions>
            {shell.can.posUse || shell.can.posSyncResolve ? <Button icon="clock" href={hrefWithBranch(`/${companyId}/sales/pos-shifts`, branch)}>{t("shifts")}</Button> : null}
            {/* the Excel (CSV) of the tab shown, with its period and branch; the profitability only for who the page shows it to */}
            {!period.blocked && (group !== "profit" || profitAllowed) ? <DownloadLink variant="button" href={`/api/sales/export/summary?company=${companyId}&group=${group}${query}${category ? `&category=${category}` : ""}`}>{te("download")}</DownloadLink> : null}
            {answer ? <PrintAction label={tPrint("print")} /> : null}
          </Actions>
        )} />
      <NoPrint><RangeFilter action={base} period={period} keep={{ group, ...(branch ? { branch } : {}) }} labels={{ from: t("from"), to: t("to"), apply: t("apply") }}
        choice={byCustomer ? { label: tc("category"), name: "category", value: category ?? "", options: [{ value: "", label: tc("categoryAll") }, ...categories.map((g) => ({ value: g.id, label: nameOf(g) }))] } : undefined} /></NoPrint>
      <NoPrint><BranchNote scope={scope} /></NoPrint>
      <SalesReports scope={scope} held={period.blocked || problem !== null} problem={problem} base={base} active={group} query={query} profitAllowed={profitAllowed}
        summary={summary?.ok ? summary.data : null} profit={profit?.ok ? profit.data : null} />
      {period.blocked ? null : <PrintReportHeader {...letterhead} title={`${t("title")} — ${t(`group.${group}`)}${chosen ? ` — ${nameOf(chosen)}` : ""}`} scope={printed} />}
    </Stack>
  );
}
