// The warehouse a NEW document starts in (O36, R42): the stock documents, the sale and the purchase forms. Pure.
import { documentBranchOrder } from "@/lib/branch/document-default";
import type { BranchRef } from "@/lib/branch/document-default";

type Warehouse = { id: string; branchId: string; isDefaultSales?: boolean };

/**
 * With a branch chosen in the shell: that branch's default sales warehouse (else its first). With «all branches»: the same in the company's
 * MAIN branch (the oldest active branch the member can see, see mainBranchId). A branch without a warehouse hands over to the next one by the
 * same rule; nothing at all gives the first warehouse offered (or "").
 */
export function defaultWarehouseId(warehouses: readonly Warehouse[], branches: readonly BranchRef[], current: string | null): string {
  for (const id of documentBranchOrder(branches, current)) {
    const here = warehouses.filter((w) => w.branchId === id);
    const pick = here.find((w) => w.isDefaultSales) ?? here[0];
    if (pick) return pick.id;
  }
  return warehouses[0]?.id ?? "";
}
