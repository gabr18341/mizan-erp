// Category tree helpers (T003 Task 9a). Pure and cycle-safe: the database forbids cycles, but a display must never loop.
import type { CategoryRow } from "@/types/inventory";

/** The category and every descendant (ids). */
export function subtreeIds(cats: Pick<CategoryRow, "id" | "parentId">[], rootId: string): string[] {
  const children = new Map<string, string[]>();
  for (const c of cats) {
    if (c.parentId) children.set(c.parentId, [...(children.get(c.parentId) ?? []), c.id]);
  }
  const seen = new Set<string>([rootId]);
  const stack = [rootId];
  while (stack.length) {
    for (const k of children.get(stack.pop()!) ?? []) {
      if (!seen.has(k)) { seen.add(k); stack.push(k); }
    }
  }
  return [...seen];
}

const byName = (a: CategoryRow, b: CategoryRow) => a.nameAr.localeCompare(b.nameAr, "ar") || a.id.localeCompare(b.id);

/** Depth-first order, parents before children, siblings by Arabic name; rows whose parent is missing are shown as roots. */
export function flattenTree(cats: CategoryRow[]): { cat: CategoryRow; depth: number }[] {
  const ids = new Set(cats.map((c) => c.id));
  const kids = new Map<string | null, CategoryRow[]>();
  for (const c of cats) {
    const key = c.parentId && ids.has(c.parentId) ? c.parentId : null;
    kids.set(key, [...(kids.get(key) ?? []), c]);
  }
  const out: { cat: CategoryRow; depth: number }[] = [];
  const seen = new Set<string>();
  const walk = (parent: string | null, depth: number) => {
    for (const c of (kids.get(parent) ?? []).sort(byName)) {
      if (seen.has(c.id)) continue;
      seen.add(c.id);
      out.push({ cat: c, depth });
      walk(c.id, depth + 1);
    }
  };
  walk(null, 0);
  return out;
}
