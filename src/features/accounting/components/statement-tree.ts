import type { StatementRow } from "@/types/accounting";

export type TreeRow = { row: StatementRow; depth: number };

/**
 * Orders statement rows as a tree by parent_id (not by code prefix) and gives each its depth, so a row placed by the
 * report under another group — the reclassified 1155 of a branch balance sheet sits under 21 with its own code — shows
 * where the report put it. Siblings keep the report's order; a row whose parent is not in the result is a root.
 * Rows are nodes by position: the same account_id never repeats in one result, but nothing here depends on it.
 */
export function treeRows(rows: readonly StatementRow[]): TreeRow[] {
  const groupIndex = new Map<string, number>();
  rows.forEach((r, i) => {
    if (r.is_group && !groupIndex.has(r.account_id)) groupIndex.set(r.account_id, i);
  });
  const children = new Map<number, number[]>();
  const roots: number[] = [];
  rows.forEach((r, i) => {
    const p = r.parent_id ? groupIndex.get(r.parent_id) : undefined;
    if (p === undefined || p === i) roots.push(i);
    else children.set(p, [...(children.get(p) ?? []), i]);
  });
  const out: TreeRow[] = [];
  const seen = new Set<number>();
  const walk = (i: number, depth: number) => {
    if (seen.has(i)) return; // defensive: a malformed cycle never loops
    seen.add(i);
    out.push({ row: rows[i], depth });
    for (const c of children.get(i) ?? []) walk(c, depth + 1);
  };
  for (const r of roots) walk(r, 0);
  return out;
}
