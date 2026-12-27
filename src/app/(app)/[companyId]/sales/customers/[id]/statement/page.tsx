import { partyRows } from "@/components/print-letterhead";
import { paperName } from "@/types/party";
import { getLocale, getTranslations } from "next-intl/server";
import { paperCurrency } from "@/lib/print/money";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { PageState } from "@/components/ui/Alert";
import { Card } from "@/components/ui/Card";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import { reportScope } from "@/components/print-scope";
import { companyLetterhead } from "../../../../print-letterhead";
import { PageHeader } from "@/components/ui/text";
import { money } from "@/features/sales/components/format";
import { errorMessage } from "@/lib/actions/error-message";
import { filterPeriod } from "@/lib/inventory/reports";
import { RangeFilter } from "@/features/sales/components/RangeFilter";
import { StatementSend } from "@/features/sales/components/StatementSend";
import { RevokeShareLink } from "@/features/sales/components/RevokeShareLink";
import { StatementView } from "@/features/sales/components/StatementView";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { phoneFix } from "@/features/sales/components/customer-links";
import { withReturn } from "@/lib/nav/return-path";
import { branchKeep, currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function StatementPage({ params, searchParams }: PageProps<"/[companyId]/sales/customers/[id]/statement">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="report" />}>
      <Statement params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Statement({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const [t, te, tx, tPrint, locale, shell] = await Promise.all([getTranslations("sales.statement"), getTranslations("errors"), getTranslations("exports"), getTranslations("printDoc"), getLocale(), getShell(companyId)]);
  if (!shell?.can.customersView) return <NoPermission />;
  const period = filterPeriod(sp);
  const [from, to] = [period.from ?? null, period.to ?? null];
  const [customer, res, templates, letterhead] = await Promise.all([salesService.customer(companyId, id), period.blocked ? null : salesService.statement(companyId, id, from, to), salesService.whatsappTemplates(companyId), companyLetterhead(companyId)]);
  if (!customer) notFound();
  // the statement covers every branch he works on, whatever branch the shell shows (branch_scoped: not the whole account)
  const printed = res?.ok ? await reportScope({ shell: { allBranches: !res.data.branch_scoped, branches: shell.branches }, from: res.data.from, to: res.data.to, period: true,
    extra: [{ term: tPrint("currency"), value: <bdi dir="ltr">{paperCurrency(res.data.currency, locale === "en")}</bdi> }], part: res.data.truncated }) : [];
  return (
    <Stack gap="lg">
      <PageHeader noPrint title={t("title", { name: customer.name })}
        actions={res?.ok ? <Actions><DownloadLink variant="button" href={`/api/sales/export/statement?company=${companyId}&customer=${id}${from ? `&from=${from}` : ""}${to ? `&to=${to}` : ""}`}>{tx("download")}</DownloadLink><PrintAction label={tPrint("print")} paper="a4" running={customer.name} /></Actions> : undefined} />
      <NoPrint><RangeFilter action={`/${companyId}/sales/customers/${id}/statement`} period={period} keep={branchKeep(currentBranchId(sp, shell.branches))}
        labels={{ from: t("from"), to: t("to"), apply: t("apply") }} /></NoPrint>
      {res?.ok ? (
        <>
          <NoPrint><StatementSend companyId={companyId} customerId={id} linked={!from && !to} canLink={shell.allBranches} template={templates.statement} phone={customer.whatsapp ?? customer.phone} name={customer.name} total={money(String(res.data.closing_balance), customer.currency)} date={res.data.to}
            phoneFix={phoneFix(companyId, { ...customer, phoneIs: customer.whatsapp ? "whatsapp" : undefined }, !!shell.can.customersManage, hrefWithBranch(withReturn(`/${companyId}/sales/customers/${id}/statement`, null, { ...period.params }), currentBranchId(sp, shell.branches)))} /></NoPrint>
          <StatementView st={res.data} />
          {shell.allBranches ? <NoPrint><Card><RevokeShareLink companyId={companyId} docType="customer_statement" docId={id} /></Card></NoPrint> : null}
          <PrintReportHeader {...letterhead} title={t("title", { name: customer.name })} scope={printed} scopeTitle={tPrint("box.statement")}
            party={{ title: tPrint("box.customer"), rows: partyRows(tPrint("customer"), { ...customer, code: res.data.customer.code, name: paperName(res.data.customer.name, customer.nameEn, { en: (await getLocale()) === "en" }) }, { ...letterhead.labels, code: tPrint("code") }) }} />
        </>
      ) : !res && !period.inverted ? null // a refused date is said at its field
        : <PageState tone="error">{res ? errorMessage(te, res) : te("form.from.after_to")}</PageState>}
    </Stack>
  );
}
