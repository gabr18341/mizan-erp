// Where a NEW document's branch, warehouse and cash box start (ruling R42, TRD 05), as one rule for every «جديد» form. Pure; read on the
// server, so the forms receive the answer and carry none of this code.
import { activeBranchesByAge, documentBranchId } from "./current-branch";

export type BranchRef = { id: string; isActive: boolean; code?: string; createdAt?: string };

/** The branches a new document may start in, best first: the shell's branch (with «all branches» the main one), then the others by age. */
export function documentBranchOrder(branches: readonly BranchRef[], current: string | null): string[] {
  const first = documentBranchId(current, branches);
  return [...(first ? [first] : []), ...activeBranchesByAge(branches).map((b) => b.id).filter((id) => id !== first)];
}

/**
 * Rows in the order of documentBranchOrder. Only byDocumentBranch makes one: a form that starts on the FIRST box of its list asks for this
 * type, so a page that hands it a list sorted by name or code (another branch's box first) does not compile. Filter before, not after.
 */
export type ByDocumentBranch<T> = T[] & { readonly __byDocumentBranch: true };

/** `rows` with the document branch's first, then the other branches' by age; inside a branch the given order stays. */
export function byDocumentBranch<T>(rows: readonly T[], branchOf: (row: T) => string, branches: readonly BranchRef[], current: string | null): ByDocumentBranch<T> {
  const order = documentBranchOrder(branches, current);
  const rank = (row: T) => { const i = order.indexOf(branchOf(row)); return i < 0 ? order.length : i; };
  return [...rows].sort((a, b) => rank(a) - rank(b)) as ByDocumentBranch<T>;
}
