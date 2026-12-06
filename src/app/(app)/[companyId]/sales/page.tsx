import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { InvoiceList } from "@/features/sales/components/InvoiceList";
import { salesService } from "@/features/sales/service";
import { getShell } from "../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function SalesPage({ params }: PageProps<"/[companyId]/sales">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Sales params={params} />
    </Suspense>
  );
}

async function Sales({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  const can = shell?.can;
  if (!can || !(can.salesCreate || can.salesPost || can.customersView || can.reports)) return <NoPermission />;
  const base = `/${companyId}/sales`;
  const recent = can.salesCreate || can.salesPost ? await salesService.invoices(companyId, { limit: 20 }) : [];
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {can.salesCreate ? <NavCard href={`${base}/new`} icon="plus" title={t("hub.newSale")} description={t("hub.newSaleDesc")} /> : null}
        {can.salesCreate || can.salesPost ? <NavCard href={`${base}/invoices`} icon="receipt" title={t("hub.invoices")} description={t("hub.invoicesDesc")} /> : null}
        {can.customersView ? <NavCard href={`${base}/debts`} icon="wallet" title={t("hub.debts")} description={t("hub.debtsDesc")} /> : null}
        {can.receiptPost ? <NavCard href={`${base}/collect`} icon="cash" title={t("hub.collect")} description={t("hub.collectDesc")} /> : null}
        {can.salesPost || can.reports ? <NavCard href={`${base}/reports`} icon="chart" title={t("hub.reports")} description={t("hub.reportsDesc")} /> : null}
      </NavCardGrid>
      {can.salesCreate || can.salesPost ? <InvoiceList companyId={companyId} rows={recent} /> : null}
    </Stack>
  );
}
