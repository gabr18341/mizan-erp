import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Button } from "@/components/ui/Button";
import { Actions, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { InvoiceList } from "@/features/sales/components/InvoiceList";
import { salesService } from "@/features/sales/service";
import { getShell } from "../shell-data";

export default function SalesPage({ params }: PageProps<"/[companyId]/sales">) {
  return (
    <Suspense fallback={null}>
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
      <Actions>
        {can.salesCreate ? <Button variant="primary" href={`${base}/new`}>{t("hub.newSale")}</Button> : null}
        {can.customersView ? <Button href={`${base}/debts`}>{t("hub.debts")}</Button> : null}
        {can.receiptPost ? <Button href={`${base}/collect`}>{t("hub.collect")}</Button> : null}
        {can.salesPost || can.reports ? <Button href={`${base}/reports`}>{t("hub.reports")}</Button> : null}
      </Actions>
      {can.salesCreate || can.salesPost ? <InvoiceList companyId={companyId} rows={recent} /> : null}
    </Stack>
  );
}
