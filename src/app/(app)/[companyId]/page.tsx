import { Suspense } from "react";
import { DashboardEmpty } from "@/features/platform/components/DashboardEmpty";
import { getShell } from "./shell-data";

export default function DashboardPage({ params }: PageProps<"/[companyId]">) {
  return (
    <Suspense fallback={null}>
      <Dashboard params={params} />
    </Suspense>
  );
}

async function Dashboard({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const data = await getShell(companyId);
  if (!data) return null; // the layout already shows the no-permission page
  return <DashboardEmpty companyName={data.company.name} />;
}
