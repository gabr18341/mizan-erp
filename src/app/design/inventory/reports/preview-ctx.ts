import type { ReportScreenCtx } from "@/features/inventory/components/reports/views-reports";
import { currentBranchId } from "@/lib/branch/current-branch";
import { searchOf } from "@/lib/inventory/reports";
import type { ShellData } from "@/types/platform";
import { sampleShell } from "../../sample";
import { storeCtx } from "../../stock-sample";

type Sp = Record<string, string | string[] | undefined>;

/** ?as=store: the storekeeper limited to the Khartoum branch, without inventory.cost.view (as in the stock previews). */
export const storeShell: ShellData = {
  ...sampleShell, role: "storekeeper", allBranches: false,
  branches: sampleShell.branches.filter((b) => storeCtx.accessible !== "all" && storeCtx.accessible.has(b.id)),
  can: { ...sampleShell.can, costView: false, stockAdjust: false, stockCountPost: false, stockOpening: false, settings: false, members: false, reports: false, itemsManage: false, pricesManage: false },
};

export function previewCtx(sp: Sp, path: string): { shell: ShellData; ctx: ReportScreenCtx } {
  const shell = sp.as === "store" ? storeShell : sampleShell;
  const branchId = currentBranchId(sp, shell.branches);
  const branch = shell.branches.find((b) => b.id === branchId);
  return {
    shell,
    ctx: { companyId: shell.company.id, companyName: shell.company.name, locale: "ar", costView: shell.can.costView, branchId,
      scopeLabel: branch ? branch.nameAr : shell.allBranches ? "كل الفروع (الشركة كلها)" : "كل فروعك", path, search: searchOf(sp) },
  };
}
