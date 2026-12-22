import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { defaultWarehouseId } from "@/features/inventory/components/stock/default-warehouse";
import { OrderForm } from "@/features/purchases/components/OrderForm";
import { purchasesService } from "@/features/purchases/service";
import { salesService } from "@/features/sales/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { todayIso } from "@/lib/date/dates";
import { documentPlace } from "@/lib/branch/document-default";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";

export default function NewOrderPage({ params, searchParams }: PageProps<"/[companyId]/purchases/orders/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewOrder params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** A new purchase order, or an open one changed (?order=<id>, while draft or sent). */
async function NewOrder({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.purchaseOrder);
  if (refusal || !shell) return refusal;
  const orderId = typeof sp.order === "string" && z.uuid().safeParse(sp.order).success ? sp.order : null;
  const [t, suppliers, warehouses, zone, order] = await Promise.all([
    getTranslations("purchases.orders"), purchasesService.suppliers(companyId), salesService.warehouses(companyId), purchasesService.companyZone(companyId),
    orderId ? purchasesService.order(companyId, orderId) : null,
  ]);
  if (orderId && (!order || (order.status !== "draft" && order.status !== "sent"))) notFound();
  const scoped = shell.allBranches ? warehouses : warehouses.filter((w) => shell.branches.some((b) => b.id === w.branchId));
  const current = currentBranchId(sp, shell.branches);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={order ? t("editTitle", { number: order.number }) : t("newTitle")} intro={t("newIntro")} />
      {/* T7-F fix 1: keyed on ?order=: editing order B after order A on the kept-alive page saved A's lines under B's id */}
      <OrderForm key={orderId ?? "new"} companyId={companyId} suppliers={suppliers} warehouses={scoped} defaultWarehouseId={defaultWarehouseId(scoped, shell.branches, current)} place={place} today={todayIso(zone)} canManageSuppliers={!!shell.can.suppliersManage}
        order={order} back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
