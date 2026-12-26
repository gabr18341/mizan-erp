import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ReturnForm } from "@/features/sales/components/ReturnForm";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function ReturnPage({ params }: PageProps<"/[companyId]/sales/invoices/[id]/return">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Return params={params} />
    </Suspense>
  );
}

async function Return({ params }: { params: Promise<{ companyId: string; id: string }> }) {
  const { companyId, id } = await params;
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.returnPost) return <NoPermission />;
  const [inv, boxes, warehouses] = await Promise.all([salesService.invoice(companyId, id), salesService.cashBoxes(companyId), salesService.warehouses(companyId)]);
  if (!inv || inv.status !== "posted") notFound();
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("return.title", { number: inv.number ?? "" })} />
      {inv.lines.length > 0 && inv.lines.every((l) => l.delivery && l.delivery.delivered === "0")
        // T012: nothing left the warehouse, so nothing comes back
        ? <Alert tone="info">{t("return.nothingDelivered")}</Alert>
        : <ReturnForm companyId={companyId} inv={inv} boxes={boxes} warehouses={warehouses.filter((w) => w.branchId === inv.branchId)} />}
    </Stack>
  );
}
