import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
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
import { purchaseShell } from "../../purchases-ctx";

export default function NewInvoicePage({ params, searchParams }: PageProps<"/[companyId]/purchases/invoices/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewInvoice params={params} searchParams={searchParams} />
    </Suspense>
  );
}

const id = (v: unknown) => (typeof v === "string" && z.uuid().safeParse(v).success ? v : null);

/** The full purchase invoice (PRD 05 §4): a new one, a saved draft (?draft=), or the invoice of an order (?order=). */
async function NewInvoice({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseInvoice || c.purchaseOrder));
  if (refusal || !shell) return refusal;
  const draftId = id(sp.draft);
  const orderId = id(sp.order);
  const [t, suppliers, warehouses, boxes, taxes, rate, zone, draft, order, openOrders] = await Promise.all([
    getTranslations("purchases.invoice"), purchasesService.suppliers(companyId), salesService.warehouses(companyId), salesService.cashBoxes(companyId),
    salesService.taxes(companyId), salesService.usdRate(companyId), purchasesService.companyZone(companyId),
    draftId ? purchasesService.invoice(companyId, draftId) : null, orderId ? purchasesService.order(companyId, orderId) : null,
    purchasesService.orders(companyId, { open: true, limit: 200 }),
  ]);
  // a draft posted meanwhile is said by the form: a 404 here replaced the success panel as soon as the page was read again after the post
  if ((draftId && !draft) || (orderId && !order)) notFound();
  const scoped = shell.allBranches ? warehouses : warehouses.filter((w) => shell.branches.some((b) => b.id === w.branchId));
  const current = currentBranchId(sp, shell.branches);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={draft ? t("draftTitle") : t("newTitle")} intro={t("newIntro")} />
      {/* T7-F fix 1: keyed on the draft, order and supplier the address names: ?draft=B after ?draft=A reused the kept-alive form with A's
          content and B's id (a save overwrote B); likewise another order or supplier */}
      <PurchaseInvoiceForm key={`${draftId ?? ""}:${orderId ?? ""}:${typeof sp.supplier === "string" ? sp.supplier : ""}`} companyId={companyId} mode="full" suppliers={suppliers} warehouses={scoped} defaultWarehouseId={defaultWarehouseId(scoped, shell.branches, current)} place={place} boxes={boxes} taxes={taxes} usdRate={rate}
        today={todayIso(zone)} draft={draft} order={order} openOrders={openOrders.map((o) => ({ id: o.id, number: o.number, supplierId: o.supplierId }))}
        initialSupplierId={typeof sp.supplier === "string" ? sp.supplier : undefined} back={safeReturnPath(sp[RETURN_PARAM], companyId)}
        can={{ manageSuppliers: !!shell.can.suppliersManage, prices: shell.can.pricesManage, itemsManage: shell.can.itemsManage, rateOverride: !!shell.can.purchaseRate, openInvoice: true, receive: !!shell.can.goodsReceiptPost,
          debts: shell.can.costView && !!(shell.can.purchasePayment || shell.can.suppliersManage) }} />
    </Stack>
  );
}
