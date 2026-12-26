import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { DeliveryForm } from "@/features/inventory/components/deliveries/DeliveryForm";
import { stockService } from "@/features/inventory/service";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { deliveriesHref, uuidParam } from "@/lib/inventory/deliveries";
import { sourceHref } from "@/lib/inventory/slips";
import { refused } from "../../voucher-pages-common";
import { deliveryCtx } from "../delivery-ctx";

/** /inventory/deliveries/new?invoice=<id>[&warehouse=<id>] «سلِّم»: from the report, the invoice, or a note. */
export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/deliveries/new">) {
  return <Suspense fallback={<RouteSkeleton variant="form" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await deliveryCtx(companyId, sp);
  if (!loaded?.shell.can.deliveryPost) return <NoPermission />;
  const { ctx } = loaded;
  const invoiceId = uuidParam(sp.invoice);
  if (!invoiceId) notFound();
  const [t, res, { today }] = await Promise.all([getTranslations("inventory.deliveries"), stockService.deliveryLoad(companyId, invoiceId), stockService.companyDay(companyId)]);
  if (!res.ok) return refused(res);
  const load = res.data;
  const invoice = sourceHref(companyId, { sourceType: "sales_invoice", sourceId: invoiceId, direction: "out" }, ctx);
  const nothing = load.deliveryMode !== "later" ? "form.notLater" : load.status !== "posted" ? "form.notPosted" : load.warehouses.length === 0 ? "form.nothing" : null;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("form.title", { number: load.number ?? "" })} intro={load.customer}
        actions={invoice ? <Button variant="ghost" href={hrefWithBranch(invoice, ctx.branch)}>{t("form.openInvoice")}</Button> : <Button variant="ghost" href={hrefWithBranch(deliveriesHref(companyId), ctx.branch)}>{t("all")}</Button>} />
      {nothing ? <Alert tone="info">{t(nothing)}</Alert>
        // what is left names the form: after a note, or a colleague's, it opens on the new rest
        : <DeliveryForm key={`${invoiceId}:${load.warehouses.flatMap((w) => w.lines.map((l) => l.remaining)).join(",")}`} companyId={companyId} load={load} today={today} warehouseId={uuidParam(sp.warehouse)} />}
    </Stack>
  );
}
