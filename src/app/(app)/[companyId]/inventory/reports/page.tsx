import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { ReportLoadingView, ReportsHubView } from "@/features/inventory/components/reports/views-reports";
import { getShell } from "../../shell-data";
import { reportCtx } from "./report-ctx";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/reports">) {
  return <Suspense fallback={<ReportLoadingView />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  // every inventory member reads the quantity reports (quantities are visible through RLS); the valuation only with inventory.cost.view
  if (!shell?.can.inventory) return <NoPermission />;
  return <ReportsHubView ctx={await reportCtx(shell, companyId, sp, `/${companyId}/inventory/reports`)} />;
}
