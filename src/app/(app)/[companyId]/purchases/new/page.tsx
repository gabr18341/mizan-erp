import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { defaultWarehouseId } from "@/features/inventory/components/stock/default-warehouse";
import { PurchaseInvoiceForm } from "@/features/purchases/components/PurchaseInvoiceForm";
import { purchasesService } from "@/features/purchases/service";
import { salesService } from "@/features/sales/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { todayIso } from "@/lib/date/dates";
import { documentPlace } from "@/lib/branch/document-default";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { purchaseShell } from "../purchases-ctx";

export default function QuickBuyPage({ params, searchParams }: PageProps<"/[companyId]/purchases/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <QuickBuy params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «اشتريت بضاعة» (PRD 05 §4, T005 Task 11): the merchant's purchase on a phone, saved and posted at once. */
async function QuickBuy({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.purchaseInvoice);
  if (refusal || !shell) return refusal;
  const [t, suppliers, warehouses, boxes, taxes, rate, zone] = await Promise.all([
    getTranslations("purchases.invoice"), purchasesService.suppliers(companyId), salesService.warehouses(companyId), salesService.cashBoxes(companyId),
    salesService.taxes(companyId), salesService.usdRate(companyId), purchasesService.companyZone(companyId),
  ]);
  const scoped = shell.allBranches ? warehouses : warehouses.filter((w) => shell.branches.some((b) => b.id === w.branchId));
  const current = currentBranchId(sp, shell.branches);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <Stack gap="lg">
      <PageHeader title={t("quickTitle")} intro={t("quickIntro")} />
      {/* T7-F fix 1: keyed on ?supplier=: another supplier's quick purchase on the kept-alive page opens on that supplier */}
      <PurchaseInvoiceForm key={typeof sp.supplier === "string" ? sp.supplier : ""} companyId={companyId} mode="quick" suppliers={suppliers} warehouses={scoped} defaultWarehouseId={defaultWarehouseId(scoped, shell.branches, current)} place={place} boxes={boxes} taxes={taxes} usdRate={rate}
        today={todayIso(zone)} initialSupplierId={typeof sp.supplier === "string" ? sp.supplier : undefined} back={safeReturnPath(sp[RETURN_PARAM], companyId)}
        can={{ manageSuppliers: !!shell.can.suppliersManage, prices: shell.can.pricesManage, itemsManage: shell.can.itemsManage, rateOverride: !!shell.can.purchaseRate, openInvoice: true, receive: !!shell.can.goodsReceiptPost,
          debts: shell.can.costView && !!(shell.can.purchasePayment || shell.can.suppliersManage) }} />
    </Stack>
  );
}
