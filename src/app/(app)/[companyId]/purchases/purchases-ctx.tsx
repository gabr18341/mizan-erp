import type { ReactNode } from "react";
import { NoPermission } from "@/components/NoPermission";
import { CostWho } from "@/features/purchases/components/CostWho";
import { hasPurchases } from "@/lib/nav/sections";
import type { ShellData, ShellPermissions } from "@/types/platform";
import { getShell } from "../shell-data";

/**
 * The shell of a purchase page and its gate: `allowed` = the purchases right(s) the page needs (the RPCs and RLS decide again). Without it
 * the no-permission page; with it but without inventory.cost.view the «من يستطيع» card (q8: every purchase figure is cost, carry 8).
 */
export async function purchaseShell(companyId: string, allowed: (c: ShellPermissions) => boolean, needsCost = true): Promise<{ shell: ShellData; refusal: null } | { shell: ShellData | null; refusal: ReactNode }> {
  const shell = await getShell(companyId);
  if (!shell || !hasPurchases(shell.can) || !allowed(shell.can)) return { shell, refusal: <NoPermission /> };
  if (needsCost && !shell.can.costView) return { shell, refusal: <CostWho /> };
  return { shell, refusal: null };
}
