import { getLocale } from "next-intl/server";
import { nameOf } from "@/features/inventory/components/format";
import type { SlipCtx } from "@/features/inventory/components/slips/slip-words";
import { stockService } from "@/features/inventory/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { canReadDeliveries } from "@/lib/nav/sections";
import type { ShellData } from "@/types/platform";
import { getShell } from "../../shell-data";

/** The shell and what the delivery pages know of the member; null = he neither hands goods over nor reads the branch's sales (the RPCs' rule). */
export async function deliveryCtx(companyId: string, sp: Record<string, string | string[] | undefined>): Promise<{ shell: ShellData; ctx: SlipCtx } | null> {
  const shell = await getShell(companyId);
  if (!shell || !canReadDeliveries(shell.can)) return null;
  const [me, people, locale] = await Promise.all([stockService.me(companyId), stockService.people(companyId), getLocale()]);
  return { shell, ctx: { companyId, branch: currentBranchId(sp, shell.branches), branchNames: Object.fromEntries(shell.branches.map((b) => [b.id, nameOf(b, locale)])), can: shell.can, allBranches: shell.allBranches,
    me, people: Object.fromEntries(people.flatMap((p) => [[p.userId, p], [p.memberId, p]])) } };
}
