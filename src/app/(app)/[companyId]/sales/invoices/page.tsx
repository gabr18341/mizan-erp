import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { InvoiceList } from "@/features/sales/components/InvoiceList";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function InvoicesPage({ params }: PageProps<"/[companyId]/sales/invoices">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Invoices params={params} />
    </Suspense>
  );
}

async function Invoices({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.salesCreate && !shell?.can.salesPost) return <NoPermission />;
  const rows = await salesService.invoices(companyId, { limit: 200 });
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("invoices.title")} />
      <InvoiceList companyId={companyId} rows={rows} />
    </Stack>
  );
}
