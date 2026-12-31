// The Excel (CSV) table of the items screen (T007 Task 15): the page's rows, read through the same itemsPage call, with the page's own
// header words. The average and last cost exist only for a member holding inventory.cost.view AND only when the read carried them.
import type { CsvCell } from "@/lib/export/csv";
import type { Tr } from "@/lib/export/route";
import type { ItemListRow } from "@/types/inventory";
import { COMPANY_TZ, todayIso } from "@/lib/date/dates";
import { slipDocument } from "@/lib/inventory/slips";
import type { UndeliveredRow } from "@/types/delivery";
import type { UnreceivedRow } from "@/types/receipt";
import type { SlipRow } from "@/types/slip";
import type { Person } from "@/types/stock";
import { IMPORT_KEYS, HEADERS } from "./components/import-columns";
import { nameOf } from "./components/format";

/** The most items one export holds (read in pages of ITEMS_EXPORT_PAGE); more = the file says so and ends. */
export const ITEMS_EXPORT_CAP = 20_000;
export const ITEMS_EXPORT_PAGE = 500;

/** T009: the import's columns after the first fourteen: the optional fields. */
const MORE_KEYS = IMPORT_KEYS.slice(IMPORT_KEYS.indexOf("sale_unit")) as ("sale_unit" | "purchase_unit" | "is_sellable" | "is_purchasable" | "min_sale_price" | "reorder_qty" | "preferred_supplier"
  | "description" | "brand" | "hs_code" | "weight_kg" | "volume_m3")[];

type Named = { id: string; nameAr: string; nameEn: string | null };

export function itemsTable(rows: ItemListRow[], ctx: { locale: string; categories: Named[]; units: Named[]; costView: boolean; suppliers?: { id: string; code: string }[]; words: { items: Tr; cost: Tr; exports: Tr } }) {
  const { words: w } = ctx;
  const category = new Map(ctx.categories.map((c) => [c.id, nameOf(c, ctx.locale)]));
  const unit = new Map(ctx.units.map((u) => [u.id, nameOf(u, ctx.locale)]));
  // the cost columns: a cost-view member AND a read that carried cost (a page read for another member has none)
  const cost = ctx.costView && rows.every((r) => r.cost !== undefined);
  // T009: the optional fields, when the read carried them, under the import file's own headers and in its words (the preferred supplier by his code)
  const more = rows.length > 0 && rows.every((r) => r.more !== undefined);
  const lang = ctx.locale === "en" ? 1 : 0;
  const supplier = new Map((ctx.suppliers ?? []).map((s) => [s.id, s.code]));
  const yes = (v: boolean) => (lang ? (v ? "yes" : "no") : v ? "نعم" : "لا");
  const moreCells = (m: NonNullable<ItemListRow["more"]>): Record<(typeof MORE_KEYS)[number], CsvCell> => ({
    sale_unit: m.saleUnitId ? unit.get(m.saleUnitId) ?? "" : "", purchase_unit: m.purchaseUnitId ? unit.get(m.purchaseUnitId) ?? "" : "", is_sellable: yes(m.isSellable),
    is_purchasable: yes(m.isPurchasable), min_sale_price: m.minSalePrice, reorder_qty: m.reorderQty,
    preferred_supplier: m.preferredSupplierId ? { text: supplier.get(m.preferredSupplierId) ?? "" } : "", description: m.description ?? "", brand: m.brand ?? "",
    hs_code: m.hsCode ? { text: m.hsCode } : "", weight_kg: m.weightKg, volume_m3: m.volumeM3,
  });
  const header = [w.items("columns.code"), w.items("columns.name"), w.items("columns.category"), w.items("columns.unit"), w.items("columns.price"), w.exports("currency"),
    w.items("columns.onHand"), ...(cost ? [w.cost("avgColumn"), w.cost("lastColumn")] : []), w.items("columns.status"), ...(more ? MORE_KEYS.map((k) => HEADERS[k][lang]) : [])];
  const out: CsvCell[][] = rows.map((r) => [
    { text: r.code }, nameOf(r, ctx.locale), r.categoryId ? category.get(r.categoryId) ?? "" : "", unit.get(r.baseUnitId) ?? "",
    r.basePrice, r.basePrice === null ? "" : r.priceCurrency,
    r.onHand, // a service has none (empty); a negative stays a number (D2)
    ...(cost ? [r.cost?.avg ?? null, r.cost?.last ?? null] : []),
    w.items(r.isActive ? "status.active" : "status.inactive"),
    ...(more && r.more ? ((cells) => MORE_KEYS.map((k) => cells[k]))(moreCells(r.more)) : []),
  ]);
  return { header, rows: out };
}

/** The most stock slips one file holds (T011); more = the file says so and ends. */
export const SLIPS_EXPORT_CAP = 5_000;
export const SLIPS_EXPORT_PAGE = 500;
/** The till's slips are whole shifts, of thousands of sales each: fewer in one read, so it stays inside the RPC's time limit. Not lower: a full file must stay within the RPC's 30 reads a minute. */
export const SLIPS_EXPORT_TILL_PAGE = 200;

/** The most lines one file of «مبيعات لم تُسلَّم» holds (T012). */
export const UNDELIVERED_EXPORT_CAP = 5_000;
export const UNDELIVERED_EXPORT_PAGE = 500;

/** The Excel (CSV) table of «مبيعات لم تُسلَّم»: the page's columns and what was delivered and cancelled of each line. Quantities only. */
export function undeliveredTable(rows: UndeliveredRow[], ctx: { locale: string; t: Tr }) {
  const col = (k: string) => ctx.t(`columns.${k}`);
  const name = (nameAr: string, nameEn: string | null) => nameOf({ nameAr, nameEn }, ctx.locale);
  return {
    header: ["customer", "invoice", "date", "days", "code", "item", "warehouse", "unit", "sold", "delivered", "cancelled", "remaining"].map(col),
    rows: rows.map((r): CsvCell[] => [r.customer, { text: r.invoiceNumber }, r.invoiceDate, r.days, { text: r.code }, name(r.nameAr, r.nameEn), name(r.warehouseAr, r.warehouseEn), name(r.unitAr, r.unitEn),
      r.sold, r.delivered, r.cancelled, r.remaining]),
  };
}

/** The most lines one file of «مشتريات لم تُستلم» holds (T013). */
export const UNRECEIVED_EXPORT_CAP = 5_000;
export const UNRECEIVED_EXPORT_PAGE = 500;

/** The Excel (CSV) table of «مشتريات لم تُستلم»: the page's columns and what arrived of each line. Quantities only, whoever asks: the file carries no money. */
export function unreceivedTable(rows: UnreceivedRow[], ctx: { locale: string; t: Tr }) {
  const col = (k: string) => ctx.t(`columns.${k}`);
  const name = (nameAr: string, nameEn: string | null) => nameOf({ nameAr, nameEn }, ctx.locale);
  return {
    header: ["supplier", "invoice", "date", "expected", "days", "code", "item", "warehouse", "unit", "ordered", "received", "remaining"].map(col),
    rows: rows.map((r): CsvCell[] => [r.supplier, { text: r.invoiceNumber }, r.invoiceDate, r.expectedDate ?? "", r.days, { text: r.code }, name(r.nameAr, r.nameEn), name(r.warehouseAr, r.warehouseEn), name(r.unitAr, r.unitEn),
      r.ordered, r.received, r.remaining]),
  };
}

/** The Excel (CSV) table of the stock slips list: a row for a row, its columns. The value exists only when EVERY read carried it (`cost`: the RPC's own cost_visible). */
export function slipsTable(rows: SlipRow[], ctx: { locale: string; people: Person[]; cost: boolean; words: { slips: Tr; cost: Tr | null; roles: Tr } }) {
  const { slips: t, roles } = ctx.words;
  const name = (ar: string, en: string | null) => nameOf({ nameAr: ar, nameEn: en }, ctx.locale);
  const by = new Map(ctx.people.map((p) => [p.userId, p]));
  const who = (s: SlipRow) => {
    if (s.users > 1) return t("several", { count: s.users });
    if (!s.createdBy) return "";
    const p = by.get(s.createdBy);
    return p ? p.email ?? (roles.has(p.role) ? roles(p.role) : p.role) : t("someone");
  };
  const source = (s: SlipRow) => {
    const beside = [s.reversal ? t("reversal") : null, s.cancelled ? t("cancelled") : null, s.shift ? t("sales", { count: s.documents }) : null].filter(Boolean);
    return `${t(`source.${s.source}`)}${beside.length ? ` (${beside.join(ctx.locale === "en" ? ", " : "، ")})` : ""}`;
  };
  // a document without a number (opening stock) is called by its day: written as the date column writes one, so Excel reads both alike
  const number = (s: SlipRow): CsvCell => (!s.shift && !s.number && s.docDate ? s.docDate.slice(0, 10) : { text: slipDocument(s, t) ?? "" });
  const header = [...["columns.date", "columns.kind", "columns.source", "paper.number", "columns.warehouse", "columns.items"].map((k) => t(k)), ...(ctx.cost && ctx.words.cost ? [ctx.words.cost("value")] : []), t("columns.by")];
  const out: CsvCell[][] = rows.map((s) => [
    todayIso(COMPANY_TZ, new Date(s.at)), t(`direction.${s.direction}`), source(s), number(s), name(s.warehouseNameAr, s.warehouseNameEn), s.items,
    ...(ctx.cost && ctx.words.cost ? [s.value ?? null] : []), who(s),
  ]);
  return { header, rows: out };
}
