// Pure helpers of the label printing screen (T003 Task 9a, fix round 2).
import { MAX_LABELS_PER_PRINT } from "@/lib/inventory/label-layout";
import type { LabelLayout } from "@/lib/inventory/label-layout";
import { normalizeQuantity, parseQuantity } from "@/lib/money/numerals";

export type LabelEntry = {
  itemUnitId: string;
  code: string;
  name: string;
  unitName: string;
  barcodes: string[];
  /** The server's price for the chosen list and branch (SDG), as text; null = none. */
  price: string | null;
  qty: string;
};

/**
 * A label count typed by a person: a whole number (Arabic digits allowed), at most one print's worth. Anything R41a refuses (a comma,
 * a loose ٬, a fraction, a sign, stray characters) counts 0 and the row shows the field error: never read as a guess.
 */
export function parseCount(text: string): number {
  const r = parseQuantity(text, { decimals: 0 });
  if (!r.ok || r.value === "") return 0;
  return Math.min(MAX_LABELS_PER_PRINT, Number(r.value));
}

/**
 * Applies the server's new prices (by unit) after the list or the branch changed. An entry the answer did not contain loses its old
 * price instead of keeping a stale one, and is reported so the screen can say so.
 */
export function repriceEntries(entries: LabelEntry[], prices: Map<string, string | null>): { entries: LabelEntry[]; missing: LabelEntry[] } {
  const missing: LabelEntry[] = [];
  const next = entries.map((e) => {
    if (prices.has(e.itemUnitId)) return { ...e, price: prices.get(e.itemUnitId) ?? null };
    missing.push(e);
    return { ...e, price: null };
  });
  return { entries: next, missing };
}

/** The branches a label's price can be for: active ones, in the order the shell gave them (the first is the default). */
export const branchesFor = <T extends { isActive: boolean }>(branches: T[]): T[] => branches.filter((b) => b.isActive);

/** A roll has no sheets, so its summary names labels only. */
export const labelSummaryKey = (l: LabelLayout): "summary" | "summaryRoll" => (l.kind === "roll" ? "summaryRoll" : "summary");

/** Typed offset text kept as the person typed it, but in Latin digits (a leading minus sign normalised); checked by parseQuantity(signed). */
export function normalizeSigned(text: string): string {
  const neg = /^\s*[-\u2212]/.test(text);
  return (neg ? "-" : "") + normalizeQuantity(text.replace(/^\s*[-\u2212]/, ""));
}

/** The list and branch the labels' prices were last fetched for. */
export type PricedFor = { listId: string; branchId: string };

/** After a re-pricing attempt: on success the requested pair; on failure the selection goes back to the pair the labels are priced for. */
export function afterReprice(pricedFor: PricedFor, requested: PricedFor, ok: boolean): { selected: PricedFor; pricedFor: PricedFor } {
  return ok ? { selected: requested, pricedFor: requested } : { selected: pricedFor, pricedFor };
}

/** Printing needs something to print, no request in flight, and prices that belong to the list and branch the summary shows. */
export const canPrint = (s: { total: number; busy: boolean; selected: PricedFor; pricedFor: PricedFor }): boolean =>
  s.total > 0 && !s.busy && s.selected.listId === s.pricedFor.listId && s.selected.branchId === s.pricedFor.branchId;
