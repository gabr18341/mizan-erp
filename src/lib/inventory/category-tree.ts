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

/** An option of a searchable category picker (the shape of SearchSelect's SelectOption). */
export type CategoryOption = { value: string; label: string; group?: string; keywords?: string };

/**
 * The tree as SearchSelect options, in flattenTree's order: a top category has no heading; a sub-category is listed under its parents'
 * path («مشروبات › غازية») instead of the dashes a plain select needs. The path and the other language's name are keywords, so typing a
 * parent's name finds its sub-categories too.
 */
export function categoryOptions(cats: CategoryRow[], locale: string): CategoryOption[] {
  const name = (c: CategoryRow) => (locale === "en" && c.nameEn ? c.nameEn : c.nameAr);
  const path: string[] = [];
  return flattenTree(cats).map(({ cat, depth }) => {
    path.length = depth;
    const parents = path.slice(0, depth);
    path.push(name(cat));
    const other = locale === "en" ? cat.nameAr : cat.nameEn;
    const option: CategoryOption = { value: cat.id, label: name(cat) };
    if (parents.length > 0) option.group = parents.join(" › ");
    const keywords = [...parents, other && other !== option.label ? other : ""].filter(Boolean).join(" ");
    if (keywords) option.keywords = keywords;
    return option;
  });
}
