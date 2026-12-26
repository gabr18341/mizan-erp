import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { QuoteForm } from "@/features/sales/components/QuoteForm";
import { canEditLines } from "@/features/sales/components/quote-model";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../../../shell-data";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function EditQuotePage({ params, searchParams }: PageProps<"/[companyId]/sales/quotes/[id]/edit">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <EditQuote params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «عدّل العرض»: a draft or sent quote's lines, customer and dates (sales_quote_save {id}); after that its page offers status and validity only. */
async function EditQuote({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.salesCreate) return <NoPermission />;
  if (!/^[0-9a-f-]{36}$/i.test(id)) notFound();
  const quote = await salesService.quote(companyId, id);
  if (!quote) notFound();
  const view = hrefWithBranch(`/${companyId}/sales/quotes/${id}`, currentBranchId(sp, shell.branches));
  if (!canEditLines(quote.status)) {
    return (
      <Stack gap="lg">
        <PageHeader eyebrow={t("eyebrow")} title={t("quotes.form.titleEdit", { number: quote.number })} />
        <Alert tone="info" action={<Button href={view}>{t("quotes.form.openQuote")}</Button>}>
          {t("quotes.form.notEditable", { status: t(`quotes.status.${quote.status}`) })}
        </Alert>
      </Stack>
    );
  }
  const [customers, taxes, lists, rate, today, own, customerType, warehouses] = await Promise.all([
    salesService.customers(companyId), salesService.taxes(companyId), salesService.priceListOptions(companyId), salesService.usdRate(companyId),
    salesService.companyToday(companyId),
    // the quote's own customer even when stopped since (the list above holds active ones only): kept on the form, never switched silently
    salesService.customerDetail(companyId, quote.customerId),
    // M5: the type a customer added from the quote starts with
    shell.can.customersManage ? salesService.customerTypeDefault(companyId) : null,
    salesService.warehouses(companyId),
  ]);
  // the quote's own branch stays offered even when the shell lists it as stopped (its prices were read there)
  const branches = shell.branches.filter((b) => b.isActive || b.id === quote.branchId).map((b) => ({ id: b.id, name: b.nameAr }));
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("quotes.form.titleEdit", { number: quote.number })} />
      <QuoteForm key={quote.id} companyId={companyId} warehouses={warehouses} branches={branches} initialBranchId={quote.branchId} customers={customers} taxes={taxes} priceLists={lists}
        usdRate={rate} today={today} canOverridePrice={!!shell.can.priceOverride} canManageCustomers={!!shell.can.customersManage} quote={quote}
        defaultCustomerType={customerType ?? undefined}
        ownCustomer={own ? { id: own.id, code: own.code, name: own.name, phone: own.phone, currency: own.currency, isCash: own.isCash, priceListId: own.priceListId, isActive: own.isActive } : null} />
    </Stack>
  );
}
