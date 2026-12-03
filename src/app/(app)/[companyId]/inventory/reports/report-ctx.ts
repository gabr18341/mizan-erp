import { getLocale, getTranslations } from "next-intl/server";
import { nameOf } from "@/features/inventory/components/format";
import type { ReportScreenCtx } from "@/features/inventory/components/reports/views-reports";
import { shellBranch } from "@/lib/branch/current-branch";
import { searchOf } from "@/lib/inventory/reports";
import type { ShellData } from "@/types/platform";

type Sp = Record<string, string | string[] | undefined>;

/** The screen context of a report page: the shell's branch (R42, one source of truth), how the scope reads, the cost permission hint. */
export async function reportCtx(shell: ShellData, companyId: string, sp: Sp, path: string): Promise<ReportScreenCtx> {
  const [locale, t] = await Promise.all([getLocale(), getTranslations("inventoryReports.filters")]);
  // the read keeps the chosen branch or null (the RPC scopes null to the member's branches); the label follows the shell's one rule
  const b = shellBranch(sp, shell);
  const branch = b.scope === "branch" ? shell.branches.find((x) => x.id === b.shown) : undefined;
  return {
    companyId, companyName: shell.company.name, locale, costView: shell.can.costView, branchId: b.current,
    scopeLabel: branch ? nameOf(branch, locale) : b.scope === "company" ? t("branchAll") : t("branchMine"),
    path, search: searchOf(sp),
  };
}
