import { getTranslations } from "next-intl/server";
import { WithReturn } from "@/components/ReturnBanner";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { NoPrint } from "@/components/ui/layout";
import { Button } from "@/components/ui/Button";
import { ReportLoadingView, ReportScreenView } from "@/features/inventory/components/reports/views-reports";
import type { ReportRead } from "@/features/inventory/components/reports/views-reports";
import { inventoryService, reportService, stockService } from "@/features/inventory/service";
import { errorMessage } from "@/lib/actions/error-message";
import { REPORT_DEFS, checkChoices, encodeAfter, isInventoryReport, queryFromSearch, searchOf } from "@/lib/inventory/reports";
import { getShell } from "../../../shell-data";
import { reportCtx } from "../report-ctx";
import { companyLetterhead } from "../../../print-letterhead";
import { hrefWithBranch } from "@/lib/branch/current-branch";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/reports/[report]">) {
  return <Suspense fallback={<ReportLoadingView />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; report: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, report }, sp] = await Promise.all([params, searchParams]);
  if (!isInventoryReport(report)) notFound();
  const shell = await getShell(companyId);
  if (!shell?.can.inventory) return <NoPermission />;
  const path = `/${companyId}/inventory/reports/${report}`;
  const ctx = await reportCtx(shell, companyId, sp, path);
  const def = REPORT_DEFS[report];
  const { query, errors: formErrors, raw } = queryFromSearch(report, sp);
  // the choices first: a warehouse or category id must be one the page offers (current branch's warehouses, the company's
  // categories) before anything is read (I2); a refused value is shown at its field and never sent
  const listed = !(def.cost === "only" && !ctx.costView);
  const [warehouses, categories, brands, te, letterhead] = await Promise.all([
    def.filters.includes("warehouse") && listed ? stockService.warehousesWithInactive(companyId) : Promise.resolve(null),
    def.filters.includes("category") && listed ? inventoryService.listCategories(companyId) : Promise.resolve(null),
    def.filters.includes("brand") && listed ? inventoryService.listBrands(companyId) : Promise.resolve([]),
    getTranslations("errors"),
    companyLetterhead(companyId),
  ]);
  const errors: Record<string, string> = { ...formErrors, ...checkChoices(query, { warehouses, categories, branchId: ctx.branchId }) };
  const bad = Object.keys(errors).length > 0;
  const res = bad ? null : await reportService.read(report, companyId, query, { branchId: ctx.branchId, costView: ctx.costView });
  const read: ReportRead | null = !res ? null : res.status === "error" ? { status: "error", message: errorMessage(te, res.result) ?? te("UNKNOWN") } : res;
  const next = res?.status === "ok" && "next" in res.view && res.view.truncated && res.view.next ? res.view.next : null;
  // T005 Task 11 (P26): the items below their minimum become draft purchase orders, one per last supplier (the orders page does it)
  const toOrders = report === "low-stock" && shell.can.costView && !!shell.can.purchaseOrder ? await getTranslations("purchases.shortages") : null;
  return (
    <WithReturn companyId={companyId} sp={sp}>
    {toOrders ? (
      <NoPrint><Alert tone="info" action={<Button icon="clipboard" href={hrefWithBranch(`/${companyId}/purchases/orders${typeof sp.warehouse === "string" ? `?shortages=${encodeURIComponent(sp.warehouse)}` : ""}`, ctx.branchId)}>{toOrders("toOrders")}</Button>}>
        {toOrders("fromReport")}
      </Alert></NoPrint>
    ) : null}
    <ReportScreenView kind={report} ctx={ctx} query={query} errors={errors} raw={raw} read={read} warehouses={warehouses ?? []} categories={categories ?? []} brands={brands}
      nextHref={next ? `${path}?${searchOf(sp, { after: encodeAfter(next) })}` : null} // branch-free: searchOf keeps every parameter of this address, the branch too
      firstHref={sp.after ? (searchOf(sp, {}, ["after"]) ? `${path}?${searchOf(sp, {}, ["after"])}` : path) : null} // branch-free: as above
      csvHref={`/api/inventory/reports/${report}?${searchOf(sp, { company: companyId, format: "csv" }, ["after"])}`}
      keepReturn={safeReturnPath(sp[RETURN_PARAM], companyId)} letterhead={letterhead} />
    </WithReturn>
  );
}
