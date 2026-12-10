// The warehouse a NEW stock document starts in (O36). Pure.
import { activeBranchesByAge, documentBranchId } from "@/lib/branch/current-branch";
import type { WarehouseOption } from "@/types/stock";

type BranchRef = { id: string; isActive: boolean; code?: string; createdAt?: string };

/**
 * With a branch chosen in the shell: that branch's default sales warehouse (else its first). With «all branches»: the same in the company's
 * MAIN branch (the oldest active branch the member can see, see mainBranchId). A branch without a warehouse hands over to the next one by the
 * same rule; nothing at all gives the first warehouse offered (or "").
 */
export function defaultWarehouseId(warehouses: readonly WarehouseOption[], branches: readonly BranchRef[], current: string | null): string {
  const first = documentBranchId(current, branches);
  const order = [...(first ? [first] : []), ...activeBranchesByAge(branches).map((b) => b.id).filter((id) => id !== first)];
  for (const id of order) {
    const here = warehouses.filter((w) => w.branchId === id);
    const pick = here.find((w) => w.isDefaultSales) ?? here[0];
    if (pick) return pick.id;
  }
  return warehouses[0]?.id ?? "";
}
