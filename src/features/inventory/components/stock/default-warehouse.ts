// The warehouse a NEW document starts in (O36, R42): the stock documents, the sale and the purchase forms. Pure.
import { documentBranchId } from "@/lib/branch/current-branch";
import type { BranchRef } from "@/lib/branch/document-default";

type Warehouse = { id: string; branchId: string; isDefaultSales?: boolean };

/**
 * The default sales warehouse (else the first) of the document's branch: the one chosen in the shell, with «all branches» the company's MAIN
 * branch (the oldest active branch the member can see, see mainBranchId). "" when that branch has none among those offered: the form says so
 * and the person chooses; another branch's warehouse is never taken silently.
 */
export function defaultWarehouseId(warehouses: readonly Warehouse[], branches: readonly BranchRef[], current: string | null): string {
  const branch = documentBranchId(current, branches);
  const here = warehouses.filter((w) => w.branchId === branch);
  return (here.find((w) => w.isDefaultSales) ?? here[0])?.id ?? "";
}
