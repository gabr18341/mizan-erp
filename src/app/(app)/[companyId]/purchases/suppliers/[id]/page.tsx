import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { SavedBefore } from "@/components/ui/SavedBefore";
import { FactGrid } from "@/components/ui/FactGrid";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { money } from "@/features/purchases/components/format";
import { supplierCredit } from "@/features/purchases/supplier-credit";
import { SupplierForm } from "@/features/purchases/components/SupplierForm";
import { SupplierOpening } from "@/features/purchases/components/SupplierOpening";
import { partiesService } from "@/features/parties/service";
import { purchasesService } from "@/features/purchases/service";
import { countryOptions } from "@/lib/text/countries";
import { currentBranchId, documentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { RETURN_PARAM, safeReturnPath, withReturn } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";

export default function SupplierPage({ params, searchParams }: PageProps<"/[companyId]/purchases/suppliers/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Supplier params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * A supplier's card: his details (changed by purchases.suppliers.manage; «فعّل» when stopped: the fix of a refused order or invoice, and
 * back), his opening balance (accounting.opening; cost, so with the cost view), and the ways to buy from him, pay him or read his statement.
 * M6: his bank data only for purchases.suppliers.manage or purchases.payment.post (supplier_bank's own rule; RLS decides again).
 */
async function Supplier({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, () => true, false);
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const [t, supplier] = await Promise.all([getTranslations("purchases.suppliers"), purchasesService.supplier(companyId, id)]);
  if (!supplier) notFound();
  const c = shell.can;
  const readsBank = !!c.suppliersManage || !!c.purchasePayment;
  // T009: what is used of the credit he gives, for who may read what we owe (the aging's rights)
  const readsDebt = c.costView && !!(c.purchasePayment || c.suppliersManage);
  const [locale, categories, debts, opening, banks, zone] = await Promise.all([
    getLocale(), partiesService.categories(companyId, "supplier"), readsDebt && supplier.creditLimit ? purchasesService.supplierDebts(companyId, id) : null,
    c.costView ? purchasesService.supplierOpening(companyId, id) : null,
    readsBank ? purchasesService.supplierBanks(companyId, { supplierId: id }) : null,
    readsBank ? purchasesService.companyZone(companyId) : undefined,
  ]);
  const credit = debts?.ok ? supplierCredit(supplier.creditLimit, debts.data.row?.balance ?? 0) : null;
  // the shell's branch goes on to every form opened from his card (R42)
  const current = currentBranchId(sp, shell.branches);
  const here = `/${companyId}/purchases/suppliers/${id}`;
  const back = safeReturnPath(sp[RETURN_PARAM], companyId);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={supplier.name} intro={supplier.code} />
      {sp.saved === "1" ? <Alert tone="success">{t("saved")}</Alert> : null}
      {sp.saved === "again" ? <SavedBefore /> : null}
      {credit ? (
        <FactGrid columns={3} items={[
          { label: t("creditLimit"), icon: "bank", value: <bdi dir="ltr">{money(credit.limit, supplier.currency)}</bdi> },
          { label: t("creditUsed"), icon: "cash", value: <bdi dir="ltr" data-testid="supplier-credit-used">{money(credit.used, supplier.currency)}</bdi>, hint: debts?.ok && debts.data.branchScoped ? t("creditPart") : undefined },
          { label: t("creditLeft"), icon: "info", value: <bdi dir="ltr" data-testid="supplier-credit-left">{money(credit.left, supplier.currency)}</bdi> },
        ]} />
      ) : null}
      {credit?.over ? <Alert tone="warning">{t("creditOverNow")}</Alert> : null}
      <SupplierForm companyId={companyId} supplier={supplier} canManage={!!c.suppliersManage} back={back} focus={sp.focus === "phone" ? "phone" : null}
        bank={banks ? banks.get(id) ?? null : undefined} zone={zone} categories={categories} countries={countryOptions(locale)}
        links={{
          statement: c.costView ? hrefWithBranch(`${here}/statement`, current) : undefined,
          pay: c.costView && c.purchasePayment ? hrefWithBranch(withReturn(`/${companyId}/purchases/payments/new?supplier=${id}`, hrefWithBranch(here, current)), current) : undefined,
          newOrder: c.costView && c.purchaseOrder && supplier.isActive ? hrefWithBranch(`/${companyId}/purchases/orders/new`, current) : undefined,
          quickBuy: c.costView && c.purchaseInvoice && supplier.isActive ? hrefWithBranch(`/${companyId}/purchases/new?supplier=${id}`, current) : undefined,
        }} />
      {c.costView ? (
        <SupplierOpening companyId={companyId} supplier={{ id: supplier.id, currency: supplier.currency, isActive: supplier.isActive }} opening={opening}
          canSet={c.opening} isOwner={shell.role === "owner"} branches={shell.branches.filter((b) => b.isActive).map((b) => ({ id: b.id, name: b.nameAr }))}
          defaultBranchId={documentBranchId(current, shell.branches)} />
      ) : null}
    </Stack>
  );
}
