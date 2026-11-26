import type { ReactNode } from "react";
import { AppShell } from "@/components/AppShell";
import { NoPermission } from "@/components/NoPermission";
import { getShell } from "./shell-data";

export async function CompanyShell({
  params,
  children,
}: {
  params: Promise<{ companyId: string }>;
  children: ReactNode;
}) {
  const { companyId } = await params;
  const data = await getShell(companyId);
  if (!data) {
    return (
      <main className="mz-auth">
        <div className="mz-auth__box">
          <NoPermission />
        </div>
      </main>
    );
  }
  return (
    <AppShell data={data}>
      {children}
    </AppShell>
  );
}
