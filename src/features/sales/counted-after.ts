// Which posted counts may have found the goods of a sale on the shelf (T014-4): the warning before it is cancelled. Pure.

/** A `sale` move of the invoice itself: goods that left the stock figures with it. An invoice delivered later has none (its delivery notes move the goods). */
export type SaleMove = { item_id: string; warehouse_id: string; move_date: string; created_at: string };
/** A counted line of a posted count. */
export type CountedLine = { item_id: string; counted_at: string | null; stock_counts: { id: string; number: string; warehouse_id: string; started_at: string } };

const dayIn = (at: string, zone: string) => new Intl.DateTimeFormat("sv-SE", { timeZone: zone, dateStyle: "short" }).format(new Date(at));

/**
 * The counts with a line of a sold item, in the warehouse it left, that was counted at or after the sale; in the order given. The clock of the sale is the one
 * the count itself uses (private.stock_count_figures, T014-1): the move's creation, or its own date when it is dated before the day it was entered. The moments
 * are the database's own texts, all in UTC: compared as texts they keep their microseconds.
 */
export function countsThatSaw(moves: readonly SaleMove[], lines: readonly CountedLine[], zone: string): { id: string; number: string }[] {
  const sold = moves.map((m) => ({ item: m.item_id, warehouse: m.warehouse_id, at: dayIn(m.move_date, zone) < dayIn(m.created_at, zone) ? m.move_date : m.created_at }));
  const found = new Map<string, string>();
  for (const { item_id, counted_at, stock_counts: k } of lines) {
    const at = counted_at ?? k.started_at;
    if (sold.some((s) => s.item === item_id && s.warehouse === k.warehouse_id && s.at <= at)) found.set(k.id, k.number);
  }
  return [...found].map(([id, number]) => ({ id, number }));
}
