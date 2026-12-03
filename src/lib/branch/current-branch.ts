// The current branch (ruling R42): ONE value owned by the app shell, carried in the `?branch=` search parameter that the accounting
// reports already read. The shell's switcher writes it, every server page reads it with these helpers, and document screens take it as
// the default of their own branch fields. It is a convenience, never a control: the RPCs check the branch scope of every call.
// Pure functions, safe on the server and in the browser.

export const BRANCH_PARAM = "branch";

/** Every non-empty `?branch=` value, in order (the accounting report filter reads them all). */
export function branchParams(sp: URLSearchParams | Record<string, string | string[] | undefined>): string[] {
  if (sp instanceof URLSearchParams) return sp.getAll(BRANCH_PARAM).filter(Boolean);
  const v = sp[BRANCH_PARAM];
  const all = v === undefined ? [] : Array.isArray(v) ? v : [v];
  return all.filter(Boolean);
}

/**
 * The shell's current branch: the first `?branch=` value when it names an active branch the member can see (the shell's list), else
 * null ("none chosen": all branches for a member who has them, the default otherwise). An unknown id is ignored, never trusted.
 */
export function currentBranchId(
  sp: URLSearchParams | Record<string, string | string[] | undefined>,
  branches: readonly { id: string; isActive: boolean }[],
): string | null {
  const first = branchParams(sp)[0];
  if (!first) return null;
  return branches.some((b) => b.id === first && b.isActive) ? first : null;
}

/** The default branch of a document field: the current branch, else the member's first active branch. Never "all branches". */
export function documentBranchId(current: string | null, branches: readonly { id: string; isActive: boolean }[]): string | null {
  if (current && branches.some((b) => b.id === current && b.isActive)) return current;
  return branches.find((b) => b.isActive)?.id ?? null;
}

/** The query string with `branch` set to `branchId` (or removed for null); every other parameter is kept as it was. */
export function searchWithBranch(search: string, branchId: string | null): string {
  const q = new URLSearchParams(search.startsWith("?") ? search.slice(1) : search);
  q.delete(BRANCH_PARAM);
  if (branchId) q.append(BRANCH_PARAM, branchId);
  return q.toString();
}

/** A link that carries the current branch (nav links, links between document screens). */
export function hrefWithBranch(href: string, branchId: string | null): string {
  const i = href.indexOf("?");
  const path = i < 0 ? href : href.slice(0, i);
  const search = searchWithBranch(i < 0 ? "" : href.slice(i + 1), branchId);
  return search ? `${path}?${search}` : path;
}
