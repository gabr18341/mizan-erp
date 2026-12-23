import { getLocale } from "next-intl/server";
import { z } from "zod";
import { nameOf } from "@/features/inventory/components/format";
import type { StockCtx } from "@/features/inventory/components/stock/views-common";
import { inventoryService, stockService } from "@/features/inventory/service";
import { defaultWarehouseId } from "@/features/inventory/components/stock/default-warehouse";
import { currentBranchId, documentBranchId } from "@/lib/branch/current-branch";
import { branchScope } from "@/lib/branch/list-scope";
import type { ShellData } from "@/types/platform";
import { canOpenStock } from "@/lib/nav/sections";
import type { WarehouseOption } from "@/types/stock";
import { getShell } from "../shell-data";

export type Area = "transfers" | "counts" | "writeOffs" | "opening" | "vouchers";
type Sp = Record<string, string | string[] | undefined>;

/** Who may open each document area (permission hints; RLS and the RPCs decide). Opening stock needs both permissions (owner decision). */
export function canOpen(shell: ShellData, area: Area): boolean {
  return canOpenStock(shell.can, area);
}

/** The shell, the caller's membership and the current branch (R42) for a document page; null = no access to this area. */
export async function stockCtx(companyId: string, sp: Sp, area: Area): Promise<{ shell: ShellData; ctx: StockCtx } | null> {
  const shell = await getShell(companyId);
  if (!shell || !canOpen(shell, area)) return null;
  const [me, locale, units, day] = await Promise.all([stockService.me(companyId), getLocale(), inventoryService.listUnits(companyId), stockService.companyDay(companyId)]);
  const c = shell.can;
  return {
    shell,
    ctx: {
      companyId, me, branch: currentBranchId(sp, shell.branches), allBranches: shell.allBranches,
      documentBranch: documentBranchId(currentBranchId(sp, shell.branches), shell.branches),
      branchNames: Object.fromEntries(shell.branches.map((b) => [b.id, nameOf(b, locale)])),
      accessible: new Set(shell.branches.filter((b) => b.isActive).map((b) => b.id)),
      can: { transfer: c.stockTransfer, count: c.stockCount, countPost: c.stockCountPost, adjust: c.stockAdjust, opening: c.stockOpening, costView: c.costView, voucher: c.stockVoucher, voucherPost: c.stockVoucherPost },
      fractions: Object.fromEntries(units.map((u) => [u.id, u.allowsFractions])),
      timezone: day.timezone, today: day.today,
    },
  };
}

/** The context of the list at inventory/`path`: it knows it is narrowed. A warehouse is of one branch, so the way to all of them drops it. */
export const listCtx = ({ shell, ctx }: { shell: ShellData; ctx: StockCtx }, sp: Sp, path: string): StockCtx =>
  ({ ...ctx, scope: branchScope(shell, sp, `/${ctx.companyId}/inventory/${path}`, ["warehouse"]) });

/** A new document's warehouse (O36): the current branch's default sales warehouse; with all branches the main branch's. */
export function defaultWarehouse(warehouses: WarehouseOption[], shell: ShellData, ctx: StockCtx): string {
  return defaultWarehouseId(warehouses, shell.branches, ctx.branch);
}

export const isUuid = (id: string) => z.uuid().safeParse(id).success;
export const tabOf = <T extends string>(sp: Sp, allowed: readonly T[], fallback: T): T => {
  const v = Array.isArray(sp.tab) ? sp.tab[0] : sp.tab;
  return (allowed as readonly string[]).includes(v ?? "") ? (v as T) : fallback;
};
