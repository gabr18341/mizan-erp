// Sample answers of report_stock_slips (design previews and tests, T011), in the RPC's own shape, so a preview goes through the same reader as a page.
// `cost` = what a holder of inventory.cost.view gets; for anyone else the RPC leaves the key out, and so does this.
import type { Json } from "@/types/database";
import { BT, I, PEOPLE, W, sampleNames, sampleWarehouses } from "./stock-sample";

const id = (n: number) => `e0000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
export const SLIP_DOCS = { sale: id(1), shift: id(2), purchase: id(3), transfer: id(4), count: id(5), writeOff: id(6), opening: id(7), issue: id(8), receipt: id(9), back: id(10), supplierBack: id(11), cancelled: id(12), other: id(13), shiftB: id(14) };
const at = (d: string) => `${d}:00+02:00`;
const wh = (w: string) => { const x = sampleWarehouses.find((y) => y.id === w)!; return { warehouse_id: w, warehouse_name: x.nameAr, warehouse_name_en: x.nameEn, branch_id: x.branchId }; };
type Row = Record<string, unknown>;
const row = (day: string, direction: "in" | "out", source: string, source_type: string, source_id: string, w: string, items: number, value: number, over: Row = {}): Row => ({
  at: at(day), direction, source, source_type, source_id, reversal: false, cancelled: false, number: null, doc_date: day.slice(0, 10), ...wh(w), items, documents: 1, created_by: PEOPLE.store, users: 1, party: null, shift: null, value, ...over,
});
const customer = { kind: "customer", name: "مطعم النيل الأزرق", name_en: "Blue Nile Restaurant" }, supplier = { kind: "supplier", name: "شركة كنانة للسكر", name_en: null };
const facing = (w: string) => ({ kind: "warehouse", name: wh(w).warehouse_name, name_en: wh(w).warehouse_name_en });
const shift = { terminal_code: "MAIN1", opened_at: at("2026-12-24T08:02"), closed_at: at("2026-12-24T16:40"), cashier_id: null };

const ROWS: Row[] = [
  row("2026-12-24T16:31", "out", "pos", "pos_shift", SLIP_DOCS.shift, W.main, 5, 418350, { doc_date: null, documents: 4, shift }),
  row("2026-12-24T14:10", "in", "sales_invoice", "sales_invoice", SLIP_DOCS.cancelled, W.main, 1, 26500, { number: "INV-MAIN-000149", reversal: true, party: customer, created_by: PEOPLE.owner }),
  row("2026-12-24T11:45", "out", "sales_invoice", "sales_invoice", SLIP_DOCS.cancelled, W.main, 1, 26500, { number: "INV-MAIN-000149", cancelled: true, party: customer, created_by: PEOPLE.owner }),
  row("2026-12-24T11:20", "out", "sales_invoice", "sales_invoice", SLIP_DOCS.sale, W.main, 3, 611900, { number: "INV-MAIN-000150", party: customer, created_by: PEOPLE.owner }),
  row("2026-12-23T15:05", "in", "purchase_invoice", "purchase_invoice", SLIP_DOCS.purchase, W.main, 2, 2650000, { number: "PINV-MAIN-000031", party: supplier, created_by: PEOPLE.manager }),
  row("2026-12-23T10:05", "in", "stock_transfer", "stock_transfer", SLIP_DOCS.transfer, W.kh, 2, 354000, { number: "TRF-MAIN-000014", party: facing(W.main) }),
  row("2026-12-23T10:05", "out", "stock_transfer", "stock_transfer", SLIP_DOCS.transfer, W.main, 2, 354000, { number: "TRF-MAIN-000014", party: facing(W.kh) }),
  row("2026-12-22T13:00", "in", "sales_return", "sales_return", SLIP_DOCS.back, W.main, 1, 53000, { number: "RET-MAIN-000009", party: customer, created_by: PEOPLE.owner }),
  row("2026-12-22T12:00", "out", "purchase_return", "purchase_return", SLIP_DOCS.supplierBack, W.main, 1, 106000, { number: "PRET-MAIN-000002", party: supplier, created_by: PEOPLE.manager }),
  row("2026-12-21T18:30", "in", "stock_count", "stock_count", SLIP_DOCS.count, W.main, 1, 1850, { number: "CNT-MAIN-000007", doc_date: null }),
  row("2026-12-21T18:30", "out", "stock_count", "stock_count", SLIP_DOCS.count, W.main, 2, 34700, { number: "CNT-MAIN-000007", doc_date: null }),
  row("2026-12-20T09:15", "out", "write_off", "stock_adjustment", SLIP_DOCS.writeOff, W.back, 1, 11100, { number: "ADJ-MAIN-000009" }),
  row("2026-12-19T09:00", "out", "manual_issue", "stock_voucher", SLIP_DOCS.issue, W.main, 1, 53000, { number: "SI-MAIN-000004" }),
  row("2026-12-18T09:00", "in", "manual_receipt", "stock_voucher", SLIP_DOCS.receipt, W.kh, 1, 18000, { number: "SR-KH-000002" }),
  row("2026-01-01T23:59", "in", "opening", "opening_stock", SLIP_DOCS.opening, W.main, 3, 1180500, { created_by: PEOPLE.owner }),
  row("2026-01-01T12:00", "in", "other", "imported_stock", SLIP_DOCS.other, W.main, 1, 1000, { doc_date: null, created_by: null, users: 0 }),
];

const line = (item: string, qty: number, unit: [string, string], base: number, value: number, batch?: string): Row => {
  const i = sampleNames.items[item], b = batch ? sampleNames.batches[batch] : null;
  return { item_id: item, code: i.code, name_ar: i.nameAr, name_en: i.nameEn, batch_no: b?.batchNo ?? null, expiry_date: b?.expiryDate ?? null, qty, unit_ar: unit[0], unit_en: unit[1], base_qty: base, base_unit_ar: "حبة", base_unit_en: "Piece", value };
};
const PIECE: [string, string] = ["حبة", "Piece"], CARTON: [string, string] = ["كرتونة", "Carton"];
const LINES: Record<string, Row[]> = {
  [SLIP_DOCS.sale]: [line(I.milk, 24, PIECE, 24, 44400, BT.milkA), line(I.milk, 6, PIECE, 6, 11100, BT.milkB), line(I.rice, 15, PIECE, 15, 123000), line(I.sugar, 2, CARTON, 48, 433400)],
  [SLIP_DOCS.shift]: [line(I.milk, 41, PIECE, 41, 75850, BT.milkA), line(I.oil, 12, PIECE, 12, 98400), line(I.rice, 18, PIECE, 18, 147600), line(I.sugar, 30, PIECE, 30, 66500), line(I.tea, 5, PIECE, 5, 30000)],
};
const SALES: Row[] = [[31, "000512", 2], [2, "000511", 3], [47, "000510", 1], [9, "000509", 4]].map(([minute, n, items], i) => row(`2026-12-24T${16 - i * 2}:${String(minute).padStart(2, "0")}`, "out", "pos", "sales_invoice", id(500 + i), W.main, Number(items),
  [96350, 142000, 26500, 153500][i], { number: `MAIN1-${n}`, party: { kind: "customer", name: "عميل نقدي", name_en: "Cash customer" } }));

const strip = (r: Row, cost: boolean): Row => {
  const { value, lines, ...rest } = r;
  return { ...rest, ...(cost ? { value } : {}), ...(Array.isArray(lines) ? { lines: lines.map((l) => strip(l as Row, cost)) } : {}) };
};
const answer = (rows: Row[], cost: boolean, over: Row = {}): Json => ({ rows: rows.map((r) => strip(r, cost)), from: "2026-01-01", to: "2026-12-25", cost_visible: cost, number_cut: false, truncated: false, next: null, ...over }) as Json;

/** The list; `warehouses` = the ones the member sees (the RPC keeps his branches). */
export const sampleSlips = (cost: boolean, warehouses: string[] = Object.values(W), more = false, over: Row = {}): Json =>
  answer(ROWS.filter((r) => warehouses.includes(String(r.warehouse_id))), cost, more ? { truncated: true, next: { at: at("2026-01-01T12:00"), key: "x" } } : over);
export const noSlips = (cost: boolean): Json => answer([], cost);
/** The slips of one document. */
export const documentSlips = (doc: string, cost: boolean): Json => answer(ROWS.filter((r) => r.source_id === doc), cost, { from: null, to: null });
/** One slip with its lines. */
export const sampleSlip = (doc: string, cost: boolean, direction?: "in" | "out"): Json => answer(ROWS.filter((r) => r.source_id === doc && (!direction || r.direction === direction)).slice(0, 1).map((r) => ({ ...r, lines: LINES[doc] ?? [line(I.sugar, 1, PIECE, 1, 2200)] })), cost, { from: null, to: null });
export const shiftSales = (cost: boolean): Json => answer(SALES, cost, { from: null, to: null });
