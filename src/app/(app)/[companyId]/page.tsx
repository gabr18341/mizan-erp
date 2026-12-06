import { Suspense } from "react";
import { OwnerDashboard } from "@/features/sales/components/OwnerDashboard";
import { salesService } from "@/features/sales/service";
import { getShell } from "./shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function DashboardPage({ params }: PageProps<"/[companyId]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="dashboard" />}>
      <Dashboard params={params} />
    </Suspense>
  );
}

async function Dashboard({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const data = await getShell(companyId);
  if (!data) return null; // the layout already shows the no-permission page
  // report_owner_dashboard decides what this member may see (a block he may not read is absent)
  const dash = await salesService.dashboard(companyId);
  return <OwnerDashboard companyId={companyId} companyName={data.company.name} data={dash} />;
}
