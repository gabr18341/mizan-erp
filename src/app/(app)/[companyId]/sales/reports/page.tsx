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

const DAY = /^\d{4}-\d{2}-\d{2}$/;
const pick = (v: string | string[] | undefined) => (typeof v === "string" && DAY.test(v) ? v : undefined);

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
  const range = { from: pick(sp.from), to: pick(sp.to), ...(branch ? { branchIds: [branch] } : {}) };
  // T009: the sales by customer may show one category of customers
  const byCustomer = group === "customer", category = byCustomer ? z.uuid().safeParse(sp.category).data : undefined;
  const categories = byCustomer ? await partiesService.categories(companyId, "customer") : [];
  const [summary, profit, letterhead] = await Promise.all([
    group === "profit" ? null : salesService.salesSummary(companyId, group as SummaryGroup, range, category),
    group === "profit" && profitAllowed ? salesService.itemProfitability(companyId, range) : null,
    companyLetterhead(companyId),
  ]);
  const base = `/${companyId}/sales/reports`;
  const scope = branchScope(shell, sp, base);
  const query = `${range.from ? `&from=${range.from}` : ""}${range.to ? `&to=${range.to}` : ""}${branch ? `&branch=${branch}` : ""}`;
  const [tc, locale] = await Promise.all([getTranslations("sales.customers"), getLocale()]);
  const nameOf = (g: PartyCategory) => (locale === "en" && g.nameEn ? g.nameEn : g.nameAr);
  const chosen = categories.find((g) => g.id === category);
  const answer = summary?.ok ? summary.data : profit?.ok ? profit.data : null;
  const printed = await reportScope({ shell, branchIds: range.branchIds, from: answer?.from ?? range.from, to: answer?.to ?? range.to, part: !!answer?.truncated });
  return (
    <Stack gap="lg">
      <PageHeader noPrint title={t("title")}
        actions={(
          <Actions>
            {shell.can.posUse || shell.can.posSyncResolve ? <Button icon="clock" href={hrefWithBranch(`/${companyId}/sales/pos-shifts`, branch)}>{t("shifts")}</Button> : null}
            {/* the Excel (CSV) of the tab shown, with its period and branch; the profitability only for who the page shows it to */}
            {group !== "profit" || profitAllowed ? <DownloadLink variant="button" href={`/api/sales/export/summary?company=${companyId}&group=${group}${query}${category ? `&category=${category}` : ""}`}>{te("download")}</DownloadLink> : null}
            {answer ? <PrintAction label={tPrint("print")} /> : null}
          </Actions>
        )} />
      <NoPrint><RangeFilter action={base} from={range.from ?? ""} to={range.to ?? ""} keep={{ group, ...(branch ? { branch } : {}) }} labels={{ from: t("from"), to: t("to"), apply: t("apply") }}
        choice={byCustomer ? { label: tc("category"), name: "category", value: category ?? "", options: [{ value: "", label: tc("categoryAll") }, ...categories.map((g) => ({ value: g.id, label: nameOf(g) }))] } : undefined} /></NoPrint>
      <NoPrint><BranchNote scope={scope} /></NoPrint>
      <SalesReports scope={scope} base={base} active={group} query={query} profitAllowed={profitAllowed}
        summary={summary?.ok ? summary.data : null} profit={profit?.ok ? profit.data : null} />
      <PrintReportHeader {...letterhead} title={`${t("title")} — ${t(`group.${group}`)}${chosen ? ` — ${nameOf(chosen)}` : ""}`} scope={printed} />
    </Stack>
  );
}
