// What the database says of a stock count before and after its post (stock_count_review, stock_count_late_sales; T014), as the screens read it. Pure.
import type { CountReview, CountReviewLine, CountTillWarning, LateCount } from "@/types/stock";

type Rec = Record<string, unknown>;
const rec = (v: unknown): Rec => (v && typeof v === "object" && !Array.isArray(v) ? (v as Rec) : {});
const list = (v: unknown): Rec[] => (Array.isArray(v) ? v.map(rec) : []);
const str = (v: unknown): string => (typeof v === "string" ? v : "");
/** a quantity as plain decimal text without trailing zeros */
const qty = (v: unknown): string => {
  const s = typeof v === "number" || typeof v === "string" ? String(v) : "0";
  return s.includes(".") ? s.replace(/0+$/, "").replace(/\.$/, "") : s;
};

/** The warnings of the review and of the post, as what the reader must do something about; any other code is not a till's. */
export function tillWarnings(warnings: unknown): CountTillWarning[] {
  return list(warnings).flatMap((w): CountTillWarning[] => {
    const d = rec(w.detail);
    if (w.code === "TILL_NOT_SYNCED") {
      return [{ code: "TILL_NOT_SYNCED", tills: list(d.terminals).map((t) => ({ code: str(t.code), name: str(t.name), lastSyncAt: str(t.last_sync_at) || null })) }];
    }
    if (w.code === "TILL_SALES_WAITING") {
      return [{ code: "TILL_SALES_WAITING", count: Number(d.count) || 0, numbers: Array.isArray(d.numbers) ? d.numbers.filter((n): n is string => typeof n === "string") : [] }];
    }
    return [];
  });
}

export function countReviewFromRpc(raw: unknown): CountReview {
  const r = rec(raw);
  return {
    lines: list(r.lines).map((l): CountReviewLine => ({ lineId: str(l.line_id), currentQty: qty(l.balance_qty), afterQty: qty(l.after_qty), correctedMoves: Number(l.corrected_moves ?? 0), correctedQty: qty(l.corrected_qty ?? 0), diffQty: qty(l.diff_qty), finalQty: qty(l.final_qty) })),
    warnings: tillWarnings(r.warnings),
  };
}

export function lateCountsFromRpc(raw: unknown): LateCount[] {
  return list(rec(raw).counts).map((c) => ({
    countId: str(c.count_id), number: str(c.number), warehouseId: str(c.warehouse_id), branchId: str(c.branch_id), sales: Number(c.sales) || 0,
    soldFrom: str(c.sold_from), soldTo: str(c.sold_to), items: list(c.items).map((i) => ({ itemId: str(i.item_id), qty: qty(i.qty) })),
  }));
}

/** At most this many items are carried in the address of a correcting count; the alert stays for the rest and offers them next. */
export const CORRECT_ITEMS_MAX = 100;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** «صحّح الجرد»: the new-count page with the warehouse and the items chosen (a path under the company). */
export const correctCountPath = (c: { warehouseId: string; items: { itemId: string }[] }): string =>
  `inventory/counts/new?warehouse=${c.warehouseId}&items=${c.items.slice(0, CORRECT_ITEMS_MAX).map((i) => i.itemId).join(",")}`;

/** What that address asks for, or null: an id that is not one is dropped, and without a warehouse and an item there is nothing to prepare. */
export function correctionAsked(sp: Record<string, string | string[] | undefined>): { warehouseId: string; itemIds: string[] } | null {
  const w = sp.warehouse, i = sp.items;
  if (typeof w !== "string" || !UUID.test(w) || typeof i !== "string") return null;
  const itemIds = [...new Set(i.split(",").filter((x) => UUID.test(x)))].slice(0, CORRECT_ITEMS_MAX);
  return itemIds.length ? { warehouseId: w, itemIds } : null;
}
