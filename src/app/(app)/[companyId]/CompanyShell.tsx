import type { ReactNode } from "react";
import { cookies } from "next/headers";
import { MENU_FOLD_COOKIE, isMenuFolded } from "@/lib/nav/menu-fold";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { NoPermission } from "@/components/NoPermission";
import { FirstVisit } from "@/features/platform/components/FirstVisit";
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
  // the desktop menu opens as the person left it (folded to its icons or open): read here so the first paint already has it
  const folded = isMenuFolded((await cookies()).get(MENU_FOLD_COOKIE)?.value);
  return (
    <AppShell logos={shellLogos} data={data} rate={rate} folded={folded}>
      {data.firstVisit ? <FirstVisit companyId={companyId} /> : null}
      {children}
    </AppShell>
  );
}
