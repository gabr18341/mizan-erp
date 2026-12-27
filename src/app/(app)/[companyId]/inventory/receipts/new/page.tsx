import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ReceiptForm } from "@/features/inventory/components/receipts/ReceiptForm";
import { stockService } from "@/features/inventory/service";
import { salesService } from "@/features/sales/service";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { uuidParam } from "@/lib/inventory/deliveries";
import { receiptsHref } from "@/lib/inventory/receipts";
import { sourceHref } from "@/lib/inventory/slips";
import { slipCtx } from "../../slips-ctx";
import { refused } from "../../voucher-pages-common";

/** /inventory/receipts/new?invoice=<id>[&warehouse=<id>] «استلم»: from the report, the purchase, or a note. */
export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/receipts/new">) {
  return <Suspense fallback={<RouteSkeleton variant="form" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await slipCtx(companyId, sp);
  if (!loaded?.shell.can.goodsReceiptPost) return <NoPermission />;
  const { ctx } = loaded;
  const invoiceId = uuidParam(sp.invoice);
  if (!invoiceId) notFound();
  const prices = ctx.can.costView && ctx.can.pricesManage;
  const [t, res, { today }, usdRate] = await Promise.all([getTranslations("inventory.receipts"), stockService.receiptLoad(companyId, invoiceId), stockService.companyDay(companyId), prices ? salesService.usdRate(companyId) : null]);
  if (!res.ok) return refused(res);
  const load = res.data;
  const invoice = sourceHref(companyId, { sourceType: "purchase_invoice", sourceId: invoiceId, direction: "in" }, ctx);
  const nothing = load.receiptMode !== "later" ? "form.notLater" : load.status !== "posted" ? "form.notPosted" : load.warehouses.length === 0 ? "form.nothing" : null;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("form.title", { number: load.number ?? "" })} intro={load.supplier}
        actions={invoice ? <Button variant="ghost" href={hrefWithBranch(invoice, ctx.branch)}>{t("form.openInvoice")}</Button> : <Button variant="ghost" href={hrefWithBranch(receiptsHref(companyId), ctx.branch)}>{t("all")}</Button>} />
      {/* not keyed on what is left: that is read again while the person writes, and what is written stays */}
      {nothing ? <Alert tone="info">{t(nothing)}</Alert>
        : <ReceiptForm key={invoiceId} companyId={companyId} load={load} today={today} warehouseId={uuidParam(sp.warehouse)} prices={prices ? { canEdit: ctx.can.itemsManage, usdRate } : null} />}
    </Stack>
  );
}
