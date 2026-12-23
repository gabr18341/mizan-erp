import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { SavedBefore } from "@/components/ui/SavedBefore";
import { similarParam } from "@/lib/actions/similar";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { CustomerForm } from "@/features/sales/components/CustomerForm";
import { CustomerOpening } from "@/features/sales/components/CustomerOpening";
import { collectHref } from "@/features/sales/components/customer-links";
import { duplicatesFromParam, parseDuplicatesParam } from "@/features/sales/customer-model";
import { partiesService } from "@/features/parties/service";
import { salesService } from "@/features/sales/service";
import { currentBranchId, documentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { getShell } from "../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function CustomerPage({ params, searchParams }: PageProps<"/[companyId]/sales/customers/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Customer params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Customer({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const [t, ts, shell] = await Promise.all([getTranslations("sales.customers"), getTranslations("sales"), getShell(companyId)]);
  const canManage = !!shell?.can.customersManage;
  if (!shell || (!shell.can.customersView && !canManage)) return <NoPermission />;
  if (!z.uuid().safeParse(id).success) notFound();
  // M5, T009: the national ID and the passport number only for a member who manages customers (customer_national_id; the table never gives it); the warnings of the save
  // that created this customer, read back from the URL: the other customers' names under RLS (one the reader cannot see is left out), and how
  // many hold the number (the count the server answered, carried in the URL: fix round 1, I2)
  const dupParam = parseDuplicatesParam(sp.dup);
  const [found, priceLists, opening, idNumbers, dupRefs, categories, cities] = await Promise.all([salesService.customerDetail(companyId, id), salesService.priceListOptions(companyId),
    shell.can.customersView || shell.can.opening ? salesService.customerOpening(companyId, id) : Promise.resolve(null),
    canManage ? salesService.customerIdNumbers(companyId, id) : Promise.resolve(undefined),
    salesService.customerRefs(companyId, dupParam.map((d) => d.customerId).filter((x) => x !== id)),
    partiesService.categories(companyId, "customer"), canManage ? salesService.customerCities(companyId) : []]);
  if (!found) notFound();
  const customer = { ...found, ...idNumbers };
  const duplicates = duplicatesFromParam(dupParam, dupRefs, id);
  // the opening is entered at a branch the member covers and the customer is open to (nav round N4 item 1)
  const openingBranches = shell.branches.filter((b) => b.isActive && (customer.allBranches || customer.branchIds.includes(b.id))).map((b) => ({ id: b.id, name: b.nameAr }));
  // it starts in the document's branch (R42); when he is not open to that one, in his only branch, else the person chooses
  const current = currentBranchId(sp, shell.branches);
  const documentBranch = documentBranchId(current, shell.branches);
  const openingBranch = openingBranches.length === 1 ? openingBranches[0].id : openingBranches.find((b) => b.id === documentBranch)?.id ?? null;
  // «حصّل من العميل» only for a customer who owes (the collect form lists debtors only); unknown balance = offered, the form decides
  const aging = shell.can.receiptPost && !customer.isCash ? await salesService.customerAging(companyId, id) : null;
  const owes = aging ? aging.balance > 0 : true;
  const focus = sp.focus === "phone" || sp.focus === "whatsapp" || sp.focus === "creditLimit" || sp.focus === "branches" ? sp.focus : null;
  const here = `/${companyId}/sales/customers/${id}`;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={customer.name} intro={customer.code} />
      {sp.saved === "1" ? <Alert tone="success">{t("saved")}</Alert> : null}
      {sp.saved === "again" ? <SavedBefore>{similarParam(sp.similar).map((x) => t(x === "tax_number" ? "dup.someTax" : "dup.someCr")).join(" ")}</SavedBefore> : null}
      <CustomerForm companyId={companyId} customer={customer} priceLists={priceLists} canManage={canManage} memberAllBranches={shell.allBranches}
        branches={shell.branches.filter((b) => b.isActive).map((b) => ({ id: b.id, name: b.nameAr }))}
        back={safeReturnPath(sp[RETURN_PARAM], companyId)} focus={focus} duplicates={duplicates} categories={categories} cities={cities}
        links={{
          statement: shell.can.customersView ? hrefWithBranch(`${here}/statement`, current) : undefined,
          collect: shell.can.receiptPost && !customer.isCash && owes ? hrefWithBranch(collectHref(companyId, id, hrefWithBranch(here, current)), current) : undefined,
          newSale: shell.can.salesCreate && shell.can.salesPost && customer.isActive && !customer.isCash ? hrefWithBranch(`/${companyId}/sales/new?customer=${id}`, current) : undefined,
        }} />
      {!customer.isCash || opening ? (
        <CustomerOpening back={safeReturnPath(sp[RETURN_PARAM], companyId)} companyId={companyId} opening={opening} canSet={shell.can.opening} isOwner={shell.role === "owner"} branches={openingBranches}
          defaultBranchId={openingBranch}
          customer={{ id: customer.id, currency: customer.currency, isCash: customer.isCash, isActive: customer.isActive, paymentTermsDays: customer.paymentTermsDays }} />
      ) : null}
    </Stack>
  );
}
