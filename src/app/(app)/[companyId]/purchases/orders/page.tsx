import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { Tabs } from "@/components/ui/Tabs";
import { PageHeader } from "@/components/ui/text";
import { defaultWarehouseId } from "@/features/inventory/components/stock/default-warehouse";
import { OrdersTable } from "@/features/purchases/components/PurchaseLists";
import { ShortagesToOrders } from "@/features/purchases/components/ShortagesToOrders";
import { purchasesService } from "@/features/purchases/service";
import { salesService } from "@/features/sales/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { documentPlace } from "@/lib/branch/document-default";
import { purchaseShell } from "../purchases-ctx";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function OrdersPage({ params, searchParams }: PageProps<"/[companyId]/purchases/orders">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Orders params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «أوامر الشراء»: the open ones first (or all), a new order, and «حوّل النقص إلى أوامر» for a member who orders (?shortages=<warehouse>). */
async function Orders({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseOrder || c.purchaseInvoice));
  if (refusal || !shell) return refusal;
  const t = await getTranslations("purchases.orders");
  const tab = sp.tab === "all" ? "all" : "open";
  const current = currentBranchId(sp, shell.branches);
  const [rows, warehouses] = await Promise.all([purchasesService.orders(companyId, { open: tab === "open", branchId: current }), shell.can.purchaseOrder ? salesService.warehouses(companyId) : []]);
  const base = `/${companyId}/purchases/orders`;
  const scoped = shell.allBranches ? warehouses : warehouses.filter((w) => shell.branches.some((b) => b.id === w.branchId));
  const scope = branchScope(shell, sp, base);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")}
        actions={shell.can.purchaseOrder ? <Button variant="primary" icon="plus" href={hrefWithBranch(`${base}/new`, current)}>{t("new")}</Button> : undefined} />
      {shell.can.purchaseOrder ? <ShortagesToOrders companyId={companyId} warehouses={scoped} defaultWarehouseId={defaultWarehouseId(scoped, shell.branches, current)} place={place} branch={current} initialWarehouse={typeof sp.shortages === "string" ? sp.shortages : undefined} /> : null}
      <BranchNote scope={scope} />
      <Tabs label={t("title")} active={tab} items={[{ id: "open", label: t("open"), href: hrefWithBranch(base, current) }, { id: "all", label: t("all"), href: hrefWithBranch(`${base}?tab=all`, current) }]} />
      <OrdersTable companyId={companyId} rows={rows} branch={current} scope={scope} />
    </Stack>
  );
}
