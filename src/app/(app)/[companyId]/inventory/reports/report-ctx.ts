import { getLocale, getTranslations } from "next-intl/server";
import { nameOf } from "@/features/inventory/components/format";
import type { ReportScreenCtx } from "@/features/inventory/components/reports/views-reports";
import { currentBranchId } from "@/lib/branch/current-branch";
import { searchOf } from "@/lib/inventory/reports";
import type { ShellData } from "@/types/platform";

type Sp = Record<string, string | string[] | undefined>;

/** The screen context of a report page: the shell's branch (R42, one source of truth), how the scope reads, the cost permission hint. */
export async function reportCtx(shell: ShellData, companyId: string, sp: Sp, path: string): Promise<ReportScreenCtx> {
  const [locale, t] = await Promise.all([getLocale(), getTranslations("inventoryReports.filters")]);
  const branchId = currentBranchId(sp, shell.branches);
  const branch = shell.branches.find((b) => b.id === branchId);
  return {
    companyId, companyName: shell.company.name, locale, costView: shell.can.costView, branchId,
    // no branch chosen: the RPC scopes to the member's branches — the whole company for an all-branch member
    scopeLabel: branch ? nameOf(branch, locale) : shell.allBranches ? t("branchAll") : t("branchMine"),
    path, search: searchOf(sp),
  };
}
