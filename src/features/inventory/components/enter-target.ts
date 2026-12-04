import type { LookupItem } from "@/types/inventory";

/**
 * The item an Enter in the search box opens. A scanner types a code and presses Enter within a few milliseconds, so the answer on
 * screen may belong to an earlier query: it counts only when it answers exactly what is in the box now.
 */
export function enterTarget(query: string, answer: { query: string; items: Pick<LookupItem, "id" | "match">[] } | undefined): string | null {
  if (!answer || answer.query !== query.trim()) return null;
  const { items } = answer;
  if (items.length === 1) return items[0].id;
  if (items[0]?.match === "barcode" || items[0]?.match === "code") return items[0].id;
  return null;
}
