import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { WithReturn } from "@/components/ReturnBanner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Form } from "@/components/ui/Form";
import { HiddenInput, Select, TextInput } from "@/components/ui/inputs";
import { Actions, FilterBar, NoPrint, Stack } from "@/components/ui/layout";
import { EmptyState } from "@/components/ui/states";
import { PageHeader } from "@/components/ui/text";
import { SuppliersTable } from "@/features/purchases/components/PurchaseLists";
import { partiesService } from "@/features/parties/service";
import { SupplierFilterFields } from "@/features/purchases/components/SupplierFilters";
import { supplierFilterQuery, supplierFilters } from "@/features/purchases/supplier-filter";
import { purchasesService } from "@/features/purchases/service";
import { RETURN_PARAM, safeReturnPath, withReturn } from "@/lib/nav/return-path";
import { purchaseShell } from "../purchases-ctx";
import { branchKeep, currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { branchScope } from "@/lib/branch/list-scope";
import { BalanceScope } from "@/components/BranchNote";

export default function SuppliersPage({ params, searchParams }: PageProps<"/[companyId]/purchases/suppliers">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Suppliers params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * «الموردون» (PRD 05 §2): search by name, code, phone or tax number (M6); active or stopped; what we owe each one (only with the cost view: it is cost, q8);
 * add one or import a file (purchases.suppliers.manage). Opened by a fix link («أضف مورداً»), the way back is offered.
 */
async function Suppliers({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, () => true, false);
  if (refusal || !shell) return refusal;
  const [t, te] = await Promise.all([getTranslations("purchases.suppliers"), getTranslations("exports")]);
  const q = typeof sp.q === "string" ? sp.q.slice(0, 100) : "";
  const status = sp.status === "inactive" || sp.status === "all" ? sp.status : "active";
  const of = supplierFilters((k) => sp[k]), ofQuery = supplierFilterQuery(of);
  const readsAging = shell.can.costView && (shell.can.purchasePayment || shell.can.suppliersManage);
  const [categories, rows, aging] = await Promise.all([partiesService.categories(companyId, "supplier"), purchasesService.suppliers(companyId, { q, status, ...of }), readsAging ? purchasesService.apAging(companyId) : null]);
  const balances = aging ? new Map(aging.rows.map((r) => [r.supplier_id, r.balance])) : undefined;
  const base = `/${companyId}/purchases/suppliers`;
  const back = safeReturnPath(sp[RETURN_PARAM], companyId);
  const canManage = !!shell.can.suppliersManage;
  return (
    <WithReturn companyId={companyId} sp={sp}>
      <Stack gap="lg">
        <PageHeader title={t("title")} intro={t("intro")} actions={(
          <Actions>
            {canManage ? <Button variant="primary" icon="plus" href={hrefWithBranch(back ? `${base}/new?return=${encodeURIComponent(back)}` : `${base}/new`, currentBranchId(sp, shell.branches))}>{t("add")}</Button> : null}
            {canManage ? <Button icon="upload" href={hrefWithBranch(`${base}/import`, currentBranchId(sp, shell.branches))}>{t("import")}</Button> : null}
            {canManage ? <Button variant="ghost" href={hrefWithBranch(withReturn(`${base}/categories`, hrefWithBranch(base, currentBranchId(sp, shell.branches))), currentBranchId(sp, shell.branches))}>{t("categoriesManage")}</Button> : null}
            {/* the Excel (CSV) of this list: the same search and filters; never bank data */}
            <NoPrint><DownloadLink variant="button" href={`/api/purchases/export/suppliers?company=${companyId}&q=${encodeURIComponent(q)}&status=${status}${ofQuery}`}>{te("download")}</DownloadLink></NoPrint>
          </Actions>
        )} />
        <Card>
          <Form key={`${q}|${status}|${ofQuery}`} action={base}>
            {Object.entries({ ...branchKeep(currentBranchId(sp, shell.branches)), ...(back ? { [RETURN_PARAM]: back } : {}) }).map(([k, v]) => <HiddenInput key={k} name={k} value={v} />)}
            <FilterBar>
              <TextInput label={t("search")} name="q" type="search" defaultValue={q} autoComplete="off" dir="auto" maxLength={100} />
              <Select label={t("status")} name="status" defaultValue={status}
                options={[{ value: "active", label: t("statusActive") }, { value: "inactive", label: t("statusInactive") }, { value: "all", label: t("statusAll") }]} />
              <SupplierFilterFields value={of} categories={categories} />
              <Button type="submit">{t("apply")}</Button>
            </FilterBar>
          </Form>
        </Card>
        {rows.length === 0 ? (
          <EmptyState action={canManage && !q && !ofQuery ? <Button variant="primary" icon="plus" href={hrefWithBranch(`${base}/new`, currentBranchId(sp, shell.branches))}>{t("add")}</Button> : undefined}>
            {q || ofQuery || status !== "active" ? t("emptySearch") : canManage ? t("empty") : `${t("empty")} ${t("whoCanAdd")}`}
          </EmptyState>
        ) : <>{balances ? <BalanceScope scope={branchScope(shell, sp, base)} /> : null}<SuppliersTable categories={categories} companyId={companyId} rows={rows} balances={balances} back={back} branch={currentBranchId(sp, shell.branches)} /></>}
      </Stack>
    </WithReturn>
  );
}
