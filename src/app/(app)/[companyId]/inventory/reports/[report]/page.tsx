import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { ReportLoadingView, ReportScreenView } from "@/features/inventory/components/reports/views-reports";
import type { ReportRead } from "@/features/inventory/components/reports/views-reports";
import { inventoryService, reportService, stockService } from "@/features/inventory/service";
import { errorMessage } from "@/lib/actions/error-message";
import { REPORT_DEFS, encodeAfter, isInventoryReport, queryFromSearch, searchOf } from "@/lib/inventory/reports";
import { getShell } from "../../../shell-data";
import { reportCtx } from "../report-ctx";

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
  const { query, errors } = queryFromSearch(report, sp);
  // a refused filter value is shown at its field; nothing is read until it is corrected
  const bad = Object.keys(errors).length > 0;
  const [res, warehouses, categories, te] = await Promise.all([
    bad ? Promise.resolve(null) : reportService.read(report, companyId, query, { branchId: ctx.branchId, costView: ctx.costView }),
    def.filters.includes("warehouse") && !(def.cost === "only" && !ctx.costView) ? stockService.warehousesWithInactive(companyId) : Promise.resolve([]),
    def.filters.includes("category") && !(def.cost === "only" && !ctx.costView) ? inventoryService.listCategories(companyId) : Promise.resolve([]),
    getTranslations("errors"),
  ]);
  const read: ReportRead | null = !res ? null : res.status === "error" ? { status: "error", message: errorMessage(te, res.result) ?? te("UNKNOWN") } : res;
  const next = res?.status === "ok" && "next" in res.view && res.view.truncated && res.view.next ? res.view.next : null;
  return (
    <ReportScreenView kind={report} ctx={ctx} query={query} errors={errors} read={read} warehouses={warehouses} categories={categories}
      nextHref={next ? `${path}?${searchOf(sp, { after: encodeAfter(next) })}` : null}
      firstHref={sp.after ? `${path}?${searchOf(sp, {}, ["after"])}` : null}
      csvHref={`/api/inventory/reports/${report}?${searchOf(sp, { company: companyId, format: "csv" }, ["after"])}`} />
  );
}
