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

/**
 * What "no branch chosen" means, as ONE rule for the shell's switcher and the inventory reports (I1). It never changes a read: the
 * pages still pass currentBranchId (null when none is chosen) and the RPCs scope null to the member's branches, as the accounting
 * reports always did. It says what that read covers, so the switcher and a report's scope line say the same thing:
 * - a chosen branch: that branch;
 * - none, all-branch member: the whole company («كل الفروع»);
 * - none, member limited to several active branches: all HIS branches («كل فروعك»), never his first one;
 * - none, member limited to one active branch: that branch, and there is no «all» to offer.
 * shown: the switcher's value ("all" or a branch id); allOption: which «all» entry the switcher lists, if any.
 */
export function shellBranch(
  sp: URLSearchParams | Record<string, string | string[] | undefined>,
  member: { allBranches: boolean; branches: readonly { id: string; isActive: boolean }[] },
): { current: string | null; shown: string; scope: "branch" | "company" | "mine"; allOption: "company" | "mine" | null } {
  const current = currentBranchId(sp, member.branches);
  const active = member.branches.filter((b) => b.isActive);
  // a limited member with several active branches, or none (N-4: the switcher's "all" value then needs its option too)
  const allOption = member.allBranches ? "company" : active.length !== 1 ? "mine" : null;
  if (current) return { current, shown: current, scope: "branch", allOption };
  if (member.allBranches) return { current, shown: "all", scope: "company", allOption };
  if (active.length === 1) return { current, shown: active[0].id, scope: "branch", allOption };
  return { current, shown: "all", scope: "mine", allOption };
}

/**
 * The company's MAIN branch among `branches` (O36): there is no flag for it, it is the branch onboarding created first, so the OLDEST
 * active branch (created_at, then code). `branches` are the ones the member can see, so a member without the main branch gets the oldest
 * of his own by the same rule. Branches without a known creation time come after the dated ones.
 */
export function mainBranchId(branches: readonly { id: string; isActive: boolean; code?: string; createdAt?: string }[]): string | null {
  return activeBranchesByAge(branches)[0]?.id ?? null;
}

/** The active branches, the main one first: oldest (created_at), then code. */
export function activeBranchesByAge<B extends { isActive: boolean; code?: string; createdAt?: string }>(branches: readonly B[]): B[] {
  const rank = (b: { createdAt?: string }) => b.createdAt ?? "\uffff";
  return branches.filter((b) => b.isActive).sort((a, b) => (rank(a) < rank(b) ? -1 : rank(a) > rank(b) ? 1 : (a.code ?? "") < (b.code ?? "") ? -1 : (a.code ?? "") > (b.code ?? "") ? 1 : 0));
}

/** The default branch of a document field: the current branch; with «all branches» the company's main branch. Never "all branches". */
export function documentBranchId(current: string | null, branches: readonly { id: string; isActive: boolean; code?: string; createdAt?: string }[]): string | null {
  if (current && branches.some((b) => b.id === current && b.isActive)) return current;
  return mainBranchId(branches);
}

/** `?at=<branch>`: the branch of the document a «new» form was opened from (an invoice's «سدّد»), which may not be the shell's. */
export const AT_PARAM = "at";

/** `search` without the place a document gave the page (`at`). */
export function withoutPlace(search: string): string {
  const q = new URLSearchParams(search);
  q.delete(AT_PARAM);
  return q.toString();
}

/** The place in a list of documents («older»: `before`, with `before_id`): it is a row of the list it was read from. */
const CURSOR = ["before", "before_id"];

/** The shell's switcher: another branch chosen ends the place a document gave the page, and starts its list from the newest. */
export function switchBranch(search: string, branchId: string | null): string {
  const q = new URLSearchParams(withoutPlace(search));
  if (q.has(CURSOR[0])) for (const k of CURSOR) q.delete(k);
  return searchWithBranch(q.toString(), branchId);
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

/** What a GET filter form keeps as hidden inputs: its submit replaces the whole query, the branch with it. */
export const branchKeep = (branchId: string | null): Record<string, string> => (branchId ? { [BRANCH_PARAM]: branchId } : {});

/** A link or move made in the browser after an action (a saved document's own page): it keeps the branch of the page it leaves (`search`). */
export function carryBranch(href: string, search: string): string {
  return hrefWithBranch(href, branchParams(new URLSearchParams(search))[0] ?? null);
}
