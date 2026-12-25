import { getLocale } from "next-intl/server";
import { nameOf } from "@/features/inventory/components/format";
import type { SlipCtx } from "@/features/inventory/components/slips/slip-words";
import { stockService } from "@/features/inventory/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import type { ShellData } from "@/types/platform";
import type { Person } from "@/types/stock";
import { getShell } from "../shell-data";

type Sp = Record<string, string | string[] | undefined>;

/** The shell and what the slip pages know of the member; null = no inventory area (every inventory member reads the slips of his branches). */
export async function slipCtx(companyId: string, sp: Sp): Promise<{ shell: ShellData; ctx: SlipCtx; people: Person[] } | null> {
  const shell = await getShell(companyId);
  if (!shell?.can.inventory) return null;
  const [me, people, locale] = await Promise.all([stockService.me(companyId), stockService.people(companyId), getLocale()]);
  return {
    shell, people,
    ctx: {
      companyId, branch: currentBranchId(sp, shell.branches), branchNames: Object.fromEntries(shell.branches.map((b) => [b.id, nameOf(b, locale)])),
      can: shell.can, allBranches: shell.allBranches, me, people: Object.fromEntries(people.flatMap((p) => [[p.userId, p], [p.memberId, p]])),
    },
  };
}
