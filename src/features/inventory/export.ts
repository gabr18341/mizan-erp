// The Excel (CSV) table of the items screen (T007 Task 15): the page's rows, read through the same itemsPage call, with the page's own
// header words. The average and last cost exist only for a member holding inventory.cost.view AND only when the read carried them.
import type { CsvCell } from "@/lib/export/csv";
import type { Tr } from "@/lib/export/route";
import type { ItemListRow } from "@/types/inventory";
import { nameOf } from "./components/format";

/** The most items one export holds (read in pages of ITEMS_EXPORT_PAGE); more = the file says so and ends. */
export const ITEMS_EXPORT_CAP = 20_000;
export const ITEMS_EXPORT_PAGE = 500;

type Named = { id: string; nameAr: string; nameEn: string | null };

export function itemsTable(rows: ItemListRow[], ctx: { locale: string; categories: Named[]; units: Named[]; costView: boolean; words: { items: Tr; cost: Tr; exports: Tr } }) {
  const { words: w } = ctx;
  const category = new Map(ctx.categories.map((c) => [c.id, nameOf(c, ctx.locale)]));
  const unit = new Map(ctx.units.map((u) => [u.id, nameOf(u, ctx.locale)]));
  // the cost columns: a cost-view member AND a read that carried cost (a page read for another member has none)
  const cost = ctx.costView && rows.every((r) => r.cost !== undefined);
  const header = [w.items("columns.code"), w.items("columns.name"), w.items("columns.category"), w.items("columns.unit"), w.items("columns.price"), w.exports("currency"),
    w.items("columns.onHand"), ...(cost ? [w.cost("avgColumn"), w.cost("lastColumn")] : []), w.items("columns.status")];
  const out: CsvCell[][] = rows.map((r) => [
    { text: r.code }, nameOf(r, ctx.locale), r.categoryId ? category.get(r.categoryId) ?? "" : "", unit.get(r.baseUnitId) ?? "",
    r.basePrice, r.basePrice === null ? "" : r.priceCurrency,
    r.onHand, // a service has none (empty); a negative stays a number (D2)
    ...(cost ? [r.cost?.avg ?? null, r.cost?.last ?? null] : []),
    w.items(r.isActive ? "status.active" : "status.inactive"),
  ]);
  return { header, rows: out };
}
