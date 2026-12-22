import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { Card } from "@/components/ui/Card";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { money } from "@/features/sales/components/format";
import { errorMessage } from "@/lib/actions/error-message";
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

const DAY = /^\d{4}-\d{2}-\d{2}$/;
const pick = (v: string | string[] | undefined) => (typeof v === "string" && DAY.test(v) ? v : null);

export default function StatementPage({ params, searchParams }: PageProps<"/[companyId]/sales/customers/[id]/statement">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="report" />}>
      <Statement params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Statement({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const [t, te, tx, shell] = await Promise.all([getTranslations("sales.statement"), getTranslations("errors"), getTranslations("exports"), getShell(companyId)]);
  if (!shell?.can.customersView) return <NoPermission />;
  const [from, to] = [pick(sp.from), pick(sp.to)];
  const [customer, res, templates] = await Promise.all([salesService.customer(companyId, id), salesService.statement(companyId, id, from, to), salesService.whatsappTemplates(companyId)]);
  if (!customer) notFound();
  return (
    <Stack gap="lg">
      <PageHeader title={t("title", { name: customer.name })}
        actions={res.ok ? <NoPrint><DownloadLink variant="button" href={`/api/sales/export/statement?company=${companyId}&customer=${id}${from ? `&from=${from}` : ""}${to ? `&to=${to}` : ""}`}>{tx("download")}</DownloadLink></NoPrint> : undefined} />
      <RangeFilter action={`/${companyId}/sales/customers/${id}/statement`} from={from ?? ""} to={to ?? ""} keep={branchKeep(currentBranchId(sp, shell.branches))}
        labels={{ from: t("from"), to: t("to"), apply: t("apply") }} />
      {res.ok ? (
        <>
          <StatementSend companyId={companyId} customerId={id} linked={!from && !to} canLink={shell.allBranches} template={templates.statement} phone={customer.phone} name={customer.name} total={money(String(res.data.closing_balance), customer.currency)} date={res.data.to}
            phoneFix={phoneFix(companyId, customer, !!shell.can.customersManage, hrefWithBranch(withReturn(`/${companyId}/sales/customers/${id}/statement`, null, { ...(from ? { from } : {}), ...(to ? { to } : {}) }), currentBranchId(sp, shell.branches)))} />
          <StatementView st={res.data} />
          {shell.allBranches ? <Card><RevokeShareLink companyId={companyId} docType="customer_statement" docId={id} /></Card> : null}
        </>
      ) : <Alert tone="error">{errorMessage(te, res)}</Alert>}
    </Stack>
  );
}
