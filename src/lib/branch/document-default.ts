// Where a NEW document's branch, warehouse and cash box start (ruling R42, TRD 05), as one rule for every «جديد» form. Pure.
import { activeBranchesByAge, currentBranchId, documentBranchId } from "./current-branch";

export type BranchRef = { id: string; isActive: boolean; code?: string; createdAt?: string };
type Sp = Record<string, string | string[] | undefined>;

/**
 * The branch a new document belongs to until the person chooses (the shell's branch, with «all branches» the main one) and the names of the
 * branches. A form starts on a warehouse or box OF THIS BRANCH or on none: it never starts on another branch's, it says there is none
 * (T007c round 2; it handed over to the next branch, and only the name in the field told).
 */
export type DocumentPlace = { branchId: string | null; names: Record<string, string> };

export function documentPlace(branches: readonly (BranchRef & { nameAr: string; nameEn?: string | null })[], current: string | null, locale: string): DocumentPlace {
  return { branchId: documentBranchId(current, branches), names: Object.fromEntries(branches.map((b) => [b.id, locale === "en" && b.nameEn ? b.nameEn : b.nameAr])) };
}

/** `?at=<branch>`: the branch of the document a «new» form was opened from (an invoice's «سدّد»), which may not be the shell's. */
export const AT_PARAM = "at";

/** The branch a new form is opened for: the document's it came from, else the shell's; an unknown or stopped one is ignored. */
export function startBranchId(sp: Sp, branches: readonly BranchRef[]): string | null {
  return currentBranchId({ branch: sp[AT_PARAM] }, branches) ?? currentBranchId(sp, branches);
}

/** `rows` as a list to choose from: the document branch's first, then the other branches' by age; inside a branch the given order stays. */
export function byDocumentBranch<T>(rows: readonly T[], branchOf: (row: T) => string, branches: readonly BranchRef[], current: string | null): T[] {
  const first = documentBranchId(current, branches);
  const order = [...(first ? [first] : []), ...activeBranchesByAge(branches).map((b) => b.id).filter((id) => id !== first)];
  const rank = (row: T) => { const i = order.indexOf(branchOf(row)); return i < 0 ? order.length : i; };
  return [...rows].sort((a, b) => rank(a) - rank(b));
}
