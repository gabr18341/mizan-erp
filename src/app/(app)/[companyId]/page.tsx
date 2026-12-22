import { Suspense } from "react";
import { OwnerDashboard } from "@/features/sales/components/OwnerDashboard";
import { salesService } from "@/features/sales/service";
import { purchasesService } from "@/features/purchases/service";
import { platformService } from "@/features/platform/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { getShell } from "./shell-data";
import { loadDashboardTrends } from "./dashboard-trends";
import { isTrendPeriod } from "@/features/sales/trend-math";
import { RouteSkeleton } from "@/components/Loaders";
import { branchScope } from "@/lib/branch/list-scope";

export default function DashboardPage({ params, searchParams }: PageProps<"/[companyId]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="dashboard" />}>
      <Dashboard params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Dashboard({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const data = await getShell(companyId);
  if (!data) return null; // the layout already shows the no-permission page
  // report_owner_dashboard decides what this member may see (a block he may not read is absent); the shell's branch narrows it (R42)
  const branch = currentBranchId(sp, data.branches);
  const c = data.can;
  // a member who reads purchase invoices but sells nothing: the RPC's `recent` is a sales block, so his latest purchases are read here (carry 7)
  const readsPurchases = c.costView && (!!c.purchaseInvoice || !!c.purchaseOrder);
  const [dash, purchases, profileIncomplete] = await Promise.all([
    salesService.dashboard(companyId, branch ? [branch] : undefined),
    readsPurchases && !(c.salesCreate || c.salesPost) ? purchasesService.invoices(companyId, { status: "posted", limit: 10, branchId: branch }) : Promise.resolve(undefined),
    // M3 «أكمل بيانات شركتك»: taxes on and no tax number on the invoices (a hint: false when it cannot be read)
    platformService.companyProfileNotice(companyId),
  ]);
  // the trends: the period from the address (?period=today|7d, this month by default), read from the existing reports once the dashboard
  // has given the company's today; each block only for a member who reads that report (the reports' own permissions decide again). Not
  // awaited: the dashboard's own figures are shown at once and these take their place when they come
  const period = isTrendPeriod(sp.period) ? sp.period : "month";
  const readsSales = !!(c.salesPost || c.reports) && dash?.sales_today !== undefined;
  const trends = dash ? {
    period, sales: readsSales, profit: dash.profit_month !== undefined,
    load: loadDashboardTrends(companyId, { dash, period, sales: readsSales, ...(branch ? { branchIds: [branch] } : {}) }),
  } : undefined;
  return <OwnerDashboard companyId={companyId} companyName={data.company.name} branch={branch} scope={branchScope(data, sp, `/${companyId}`)} data={dash} trends={trends} openBranches={data.branches.filter((b) => b.isActive).map((b) => b.id)} purchases={purchases} profileIncomplete={profileIncomplete}
    can={{ sell: data.can.salesCreate && data.can.salesPost, collect: data.can.receiptPost, posReview: !!data.can.posSyncResolve,
      expense: data.can.expense, inventory: data.can.inventory, pos: !!data.can.posUse,
      salesReports: data.can.salesPost || data.can.reports, incomeStatement: !!c.reports,
      buy: c.costView && !!c.purchaseInvoice, payables: c.costView && !!(c.purchasePayment || c.suppliersManage) }} />;
}
