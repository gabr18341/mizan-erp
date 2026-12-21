import { notFound } from "next/navigation";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { ReportLoadingView, ReportScreenView } from "@/features/inventory/components/reports/views-reports";
import type { ReportRead } from "@/features/inventory/components/reports/views-reports";
import { REPORT_DEFS, checkChoices, encodeAfter, isInventoryReport, queryFromSearch, searchOf, toView } from "@/lib/inventory/reports";
import { sampleRate } from "../../../accounting-sample";
import { sampleCategories } from "../../../inventory-sample";
import { sampleReport } from "../../../inventory-reports-sample";
import { sampleWarehouses, storeWarehouses } from "../../../stock-sample";
import { previewCtx } from "../preview-ctx";
import { letterheadFrom } from "@/components/print-letterhead";
import { sampleCompany, sampleLogo } from "../../../print-sample";

/**
 * One inventory report with sample data (T003 9c), through the same view and mapping as the page. ?as=store: the Khartoum storekeeper
 * without inventory.cost.view (cost keys absent as the RPC drops them; the valuation is restricted, never read); ?state=empty|capped|loading|
 * needItem|itemNotFound|error.
 */
export default function ReportPreview({ params, searchParams }: PageProps<"/design/inventory/reports/[report]">) {
  return <Suspense fallback={null}><DesignGate><Body params={params} searchParams={searchParams} /></DesignGate></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ report: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ report }, sp] = await Promise.all([params, searchParams]);
  if (!isInventoryReport(report)) notFound();
  const path = `/design/inventory/reports/${report}`;
  const { shell, ctx } = previewCtx(sp, path);
  const def = REPORT_DEFS[report];
  const state = typeof sp.state === "string" ? sp.state : undefined;
  if (state === "loading") return <AppShell logos={shellLogos} data={shell} rate={sampleRate}><ReportLoadingView /></AppShell>;
  const { query, errors: formErrors, raw } = queryFromSearch(report, sp);
  const warehouses = sp.as === "store" ? storeWarehouses : sampleWarehouses;
  // as the page: a choice outside the offered lists is refused before anything is read (I2)
  const errors: Record<string, string> = { ...formErrors, ...checkChoices(query, {
    warehouses: def.filters.includes("warehouse") ? warehouses : null, categories: def.filters.includes("category") ? sampleCategories : null, branchId: ctx.branchId }) };
  if (report === "item-card" && !query.itemCode && state !== "needItem") query.itemCode = "SUG1";
  // as the page: a refused filter value is shown at its field and nothing is read
  const read: ReportRead | null = def.cost === "only" && !ctx.costView ? { status: "restricted" }
    : Object.keys(errors).length ? null
    : state === "needItem" ? { status: "needItem" }
    : state === "itemNotFound" ? { status: "itemNotFound", code: query.itemCode ?? "ZZ9" }
    : state === "error" ? { status: "error", message: "طلبات كثيرة في وقت قصير — انتظر دقيقة ثم أعد المحاولة" }
    : (() => {
        const view = toView(report, sampleReport(report, { cost: ctx.costView, state: state === "empty" || state === "capped" ? state : undefined, warehouse: sp.as === "store" ? "KH" : undefined }), ctx.costView);
        return { status: "ok" as const, view, item: report === "item-card" ? { code: "SUG1", nameAr: "سكر الأمل 1 كيلو", nameEn: null } : null, capped: view.truncated };
      })();
  const letterhead = await letterheadFrom(sampleCompany, sampleLogo);
  const next = read?.status === "ok" && "next" in read.view && read.view.truncated && read.view.next ? read.view.next : null;
  return (
    <AppShell logos={shellLogos} data={shell} rate={sampleRate}>
      <ReportScreenView kind={report} ctx={ctx} query={query} errors={errors} raw={raw} read={read}
        warehouses={warehouses} categories={sampleCategories}
        nextHref={next ? `${path}?${searchOf(sp, { after: encodeAfter(next) })}` : null}
        firstHref={sp.after ? (searchOf(sp, {}, ["after"]) ? `${path}?${searchOf(sp, {}, ["after"])}` : path) : null}
        csvHref={`${path}?${searchOf(sp, { format: "csv" })}`} letterhead={letterhead} />
    </AppShell>
  );
}
