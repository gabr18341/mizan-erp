import type { ReactNode } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { NoPermission } from "@/components/NoPermission";
import { accountingService } from "@/features/accounting/service";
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
  // The rate is read only for a member (getShell is null otherwise); RLS decides visibility either way.
  const rate = data ? await accountingService.currentRate(companyId) : null;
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
    <AppShell logos={shellLogos} data={data} rate={rate}>
      {children}
    </AppShell>
  );
}
