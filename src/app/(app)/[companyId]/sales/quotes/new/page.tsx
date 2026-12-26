import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { QuoteForm } from "@/features/sales/components/QuoteForm";
import { salesService } from "@/features/sales/service";
import { currentBranchId, documentBranchId } from "@/lib/branch/current-branch";
import { getShell } from "../../../shell-data";

export default function NewQuotePage({ params, searchParams }: PageProps<"/[companyId]/sales/quotes/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewQuote params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «عرض سعر جديد»: sales_quote_save needs sales.invoice.create at the quote's branch (the shell's current branch, else the main one). */
async function NewQuote({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.salesCreate) return <NoPermission />;
  const [customers, taxes, lists, rate, today, customerType, warehouses] = await Promise.all([
    salesService.customers(companyId), salesService.taxes(companyId), salesService.priceListOptions(companyId), salesService.usdRate(companyId),
    salesService.companyToday(companyId),
    // M5: the type a customer added from the quote starts with
    shell.can.customersManage ? salesService.customerTypeDefault(companyId) : null,
    salesService.warehouses(companyId),
  ]);
  const branches = shell.branches.filter((b) => b.isActive).map((b) => ({ id: b.id, name: b.nameAr }));
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("quotes.form.titleNew")} />
      <QuoteForm companyId={companyId} warehouses={warehouses} branches={branches} initialBranchId={documentBranchId(currentBranchId(sp, shell.branches), shell.branches)}
        customers={customers} taxes={taxes} priceLists={lists} usdRate={rate} today={today} canOverridePrice={!!shell.can.priceOverride}
        canManageCustomers={!!shell.can.customersManage} defaultCustomerType={customerType ?? undefined} />
    </Stack>
  );
}
