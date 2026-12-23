import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { FixLink } from "@/components/ui/FixLink";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { defaultWarehouseId } from "@/features/inventory/components/stock/default-warehouse";
import { SaleForm } from "@/features/sales/components/SaleForm";
import { stockService } from "@/features/inventory/service";
import { salesService } from "@/features/sales/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { documentPlace } from "@/lib/branch/document-default";
import { getShell } from "../../shell-data";
import { canContinueDraft } from "@/features/sales/components/draft-owner";
import { RouteSkeleton } from "@/components/Loaders";

export default function NewSalePage({ params, searchParams }: PageProps<"/[companyId]/sales/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewSale params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function NewSale({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  // «اعتمد البيع» saves AND posts: a member who may only prepare drafts would be refused on every press (E4-I4)
  if (!shell?.can.salesCreate || !shell.can.salesPost) return <NoPermission />;
  // ?draft=<id>: a draft listed under «مسودات», continued here (review I-2); a draft that is no longer a draft opens a blank form
  const draftId = typeof sp.draft === "string" && /^[0-9a-f-]{36}$/i.test(sp.draft) ? sp.draft : null;
  const [warehouses, customers, boxes, taxes, priceLists, rate, step, found, me, customerType] = await Promise.all([
    salesService.warehouses(companyId), salesService.customers(companyId), salesService.cashBoxes(companyId),
    salesService.taxes(companyId), salesService.priceLists(companyId), salesService.usdRate(companyId), salesService.priceStep(companyId),
    draftId ? salesService.draft(companyId, draftId) : null, salesService.currentUserId(),
    // M5: the type a customer added from the sale starts with
    shell.can.customersManage ? salesService.customerTypeDefault(companyId) : null,
  ]);
  // one's OWN draft is continued (R1-I-1), another user's only by a member who may cancel drafts (S7); else a blank form
  const draft = found && canContinueDraft(found, me, shell.can.salesCancel) ? found : null;
  // the draft's warehouse stopped since: read by name, so the form says it instead of moving the sale to another one (T007c round 3)
  const off = draft && !warehouses.some((w) => w.id === draft.warehouseId) ? (await stockService.warehousesWithInactive(companyId)).find((w) => w.id === draft.warehouseId) : undefined;
  const customerParam = typeof sp.customer === "string" && /^[0-9a-f-]{36}$/i.test(sp.customer) ? sp.customer : null;
  // R42/O36: the current branch's sales warehouse; with «all branches» the main branch's (the inventory documents' rule)
  const initial = defaultWarehouseId(warehouses, shell.branches, currentBranchId(sp, shell.branches));
  const current = currentBranchId(sp, shell.branches);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("sale.title")} />
      {found && !draft ? <Alert tone="warning" action={<FixLink fix={{ id: "drafts" }} />}>{t("sale.notOwnDraft")}</Alert> : null}
      {/* T7-F fix 1: the form is keyed on what the address names: ?customer=B after ?customer=A (a search-param-only navigation reuses the
          kept-alive page) starts over on B, never A's sale for B; an unsaved sale left behind is kept and offered back («أكمل ما كتبت») */}
      <SaleForm key={draft?.id ?? `new:${customerParam ?? ""}`} companyId={companyId} warehouses={warehouses} customers={customers} boxes={boxes} taxes={taxes} priceLists={priceLists}
        usd={rate === null ? null : { rate, step }} draft={draft} stoppedWarehouse={off ? { id: off.id, name: off.nameAr, branchId: off.branchId } : null}
        initialWarehouseId={initial} place={place} canCancelDraft={shell.can.salesCancel}
        canManageCustomers={!!shell.can.customersManage} canCollect={shell.can.receiptPost} canRates={shell.can.rates} canAccounts={shell.can.accounts}
        defaultCustomerType={customerType ?? undefined}
        stashScope={me ? { userId: me, branch: current ?? "all" } : null}
        initialCustomerId={customerParam} />
    </Stack>
  );
}
