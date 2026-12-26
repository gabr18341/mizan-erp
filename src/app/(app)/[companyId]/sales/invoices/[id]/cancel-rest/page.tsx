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

/** «ألغِ الباقي» (T012): a credit note for what was sold and never delivered; the reservation is released and no stock moves. */
export default function CancelRestPage({ params }: PageProps<"/[companyId]/sales/invoices/[id]/cancel-rest">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <CancelRest params={params} />
    </Suspense>
  );
}

async function CancelRest({ params }: { params: Promise<{ companyId: string; id: string }> }) {
  const { companyId, id } = await params;
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.returnPost) return <NoPermission />;
  const [inv, boxes] = await Promise.all([salesService.invoice(companyId, id), salesService.cashBoxes(companyId)]);
  if (!inv || inv.status !== "posted") notFound();
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("return.restTitle", { number: inv.number ?? "" })} />
      {inv.lines.every((l) => !l.delivery || l.delivery.remaining === "0")
        ? <Alert tone="info">{t("return.restNothing")}</Alert>
        : <ReturnForm companyId={companyId} inv={inv} boxes={boxes} rest />}
    </Stack>
  );
}
