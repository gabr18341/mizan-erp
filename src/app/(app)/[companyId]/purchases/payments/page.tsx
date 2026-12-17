import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PaymentsTable } from "@/features/purchases/components/PurchaseLists";
import { purchasesService } from "@/features/purchases/service";
import { purchaseShell } from "../purchases-ctx";

export default function PaymentsPage({ params }: PageProps<"/[companyId]/purchases/payments">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Payments params={params} />
    </Suspense>
  );
}

async function Payments({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.purchasePayment);
  if (refusal || !shell) return refusal;
  const t = await getTranslations("purchases.payments");
  const rows = await purchasesService.payments(companyId);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} actions={<Button variant="primary" icon="cash" href={`/${companyId}/purchases/payments/new`}>{t("new")}</Button>} />
      <PaymentsTable companyId={companyId} rows={rows} />
    </Stack>
  );
}
