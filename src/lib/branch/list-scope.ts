// The scope line of a list that follows the shell's branch (R42). Server pages only: kept out of current-branch.ts, which every page's bundle carries.
import { currentBranchId, switchBranch } from "./current-branch";

/** What a list narrowed to the shell's branch says of itself (BranchNote), and the way to the same list in every branch he covers. */
export type BranchScope = { branchId: string; nameAr: string; nameEn: string | null; every: "company" | "mine"; allHref: string };

/**
 * The scope of the list at `path`: null when no branch is chosen (the whole list, as ever) or when he sees one branch only (nothing is left
 * out). The link keeps the other filters; `drop` = those that belong to the branch itself (a warehouse of it).
 */
export function branchScope(shell: { allBranches: boolean; branches: readonly { id: string; isActive: boolean; nameAr: string; nameEn?: string | null }[] },
  sp: Record<string, string | string[] | undefined>, path: string, drop: string[] = []): BranchScope | null {
  const branchId = currentBranchId(sp, shell.branches);
  const b = shell.branches.find((x) => x.id === branchId);
  if (!b || shell.branches.length < 2) return null;
  const q = new URLSearchParams(Object.entries(sp).flatMap(([k, v]) => (v === undefined || drop.includes(k) ? [] : [v].flat().map((x) => [k, x]))));
  const search = switchBranch(q.toString(), null);
  return { branchId: b.id, nameAr: b.nameAr, nameEn: b.nameEn ?? null, every: shell.allBranches ? "company" : "mine", allHref: search ? `${path}?${search}` : path };
}
