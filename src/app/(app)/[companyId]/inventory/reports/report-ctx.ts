import { getLocale, getTranslations } from "next-intl/server";
import { nameOf } from "@/features/inventory/components/format";
import type { ReportScreenCtx } from "@/features/inventory/components/reports/views-reports";
import { shellBranch } from "@/lib/branch/current-branch";
import { searchOf } from "@/lib/inventory/reports";
import { canReadGoodsReceipts } from "@/lib/nav/sections";
import type { ShellData } from "@/types/platform";

type Sp = Record<string, string | string[] | undefined>;

/**
 * The stock scope of a screen (R42, one source of truth): the branch the read keeps (the chosen one, or null: every branch of the
 * member, which the RPCs and RLS scope) and how it reads (a branch name, «كل فروعك», or the whole company). The inventory reports and
 * the item screens' quantities (T007 Task 6) use this one rule, so a figure and its report always cover the same warehouses.
 */
export async function stockScope(shell: ShellData, sp: Sp): Promise<{ branchId: string | null; scopeLabel: string; locale: string }> {
  const [locale, t] = await Promise.all([getLocale(), getTranslations("inventoryReports.filters")]);
  const b = shellBranch(sp, shell);
  const branch = b.scope === "branch" ? shell.branches.find((x) => x.id === b.shown) : undefined;
  return { branchId: b.current, scopeLabel: branch ? nameOf(branch, locale) : b.scope === "company" ? t("branchAll") : t("branchMine"), locale };
}

/** The screen context of a report page: the shell's branch (R42, one source of truth), how the scope reads, the cost permission hint. */
export async function reportCtx(shell: ShellData, companyId: string, sp: Sp, path: string): Promise<ReportScreenCtx> {
  const { branchId, scopeLabel, locale } = await stockScope(shell, sp);
  return { companyId, companyName: shell.company.name, locale, costView: shell.can.costView, branchId, scopeLabel, path, search: searchOf(sp), unreceived: canReadGoodsReceipts(shell.can) };
}
