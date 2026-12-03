import type { ReportScreenCtx } from "@/features/inventory/components/reports/views-reports";
import { shellBranch } from "@/lib/branch/current-branch";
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

/** ?as=multi: a branch manager limited to both sample branches (not all-branch): no ?branch= reads all HIS branches («كل فروعك»). */
export const multiShell: ShellData = { ...sampleShell, role: "branch_manager", allBranches: false };

export function previewCtx(sp: Sp, path: string): { shell: ShellData; ctx: ReportScreenCtx } {
  const shell = sp.as === "store" ? storeShell : sp.as === "multi" ? multiShell : sampleShell;
  const b = shellBranch(sp, shell);
  const branch = b.scope === "branch" ? shell.branches.find((x) => x.id === b.shown) : undefined;
  return {
    shell,
    ctx: { companyId: shell.company.id, companyName: shell.company.name, locale: "ar", costView: shell.can.costView, branchId: b.current,
      scopeLabel: branch ? branch.nameAr : b.scope === "company" ? "كل الفروع (الشركة كلها)" : "كل فروعك", path, search: searchOf(sp) },
  };
}
