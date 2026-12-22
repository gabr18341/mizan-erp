// Where a NEW document's branch, warehouse and cash box start (ruling R42, TRD 05), as one rule for every «جديد» form. Pure.
import { activeBranchesByAge, AT_PARAM, currentBranchId, documentBranchId } from "./current-branch";

export type BranchRef = { id: string; isActive: boolean; code?: string; createdAt?: string };
type Sp = Record<string, string | string[] | undefined>;

/**
 * The branch a new document belongs to until the person chooses (the shell's branch, with «all branches» the main one) and the names of the
 * branches. A form starts on a warehouse or box OF THIS BRANCH or on none: it never starts on another branch's, it says there is none
 * (T007c round 2; it handed over to the next branch, and only the name in the field told). `shell`: the branch the person works in as the
 * shell shows it (with «all branches» the main one): an option of any OTHER branch carries its branch's name, the document's own included
 * when a payment or a run belongs to another branch than the shell's.
 */
export type DocumentPlace = { branchId: string | null; shell: string | null; names: Record<string, string> };

export function documentPlace(branches: readonly (BranchRef & { nameAr: string; nameEn?: string | null })[], current: string | null, locale: string, shell: string | null = current): DocumentPlace {
  return { branchId: documentBranchId(current, branches), shell: documentBranchId(shell, branches), names: Object.fromEntries(branches.map((b) => [b.id, locale === "en" && b.nameEn ? b.nameEn : b.nameAr])) };
}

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
