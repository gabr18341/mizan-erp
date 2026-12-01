/**
 * Is a report's branch scope the whole company? report_interbranch labels its total the company balance (which must be
 * zero) only then. From the browser's side that is knowable only for a member with all_branches whose report is not
 * narrowed: no branch filter, or a filter listing every branch. A branch-limited member always gets the neutral label,
 * since the UI cannot count branches it cannot see (the safe side: a partial sum is never called "must be zero").
 */
export function isWholeCompany(
  allBranches: boolean,
  branches: readonly { id: string }[],
  filterIds: readonly string[] | undefined,
): boolean {
  if (!allBranches) return false;
  if (!filterIds?.length) return true;
  return branches.length > 0 && branches.every((b) => filterIds.includes(b.id));
}
