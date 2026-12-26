// Sample answers of the ten inventory report RPCs (design previews, T003 9c), in the RPCs' own shape (migration 11), so the previews go
// through the same mapping (toView) as a real page. «with cost» answers are what a member holding inventory.cost.view gets; the RPC drops the
// cost keys for anyone else, and `stripCost` does the same here.
import type { InventoryReport } from "@/lib/inventory/reports";

const ITEMS = [
  { id: "i1", code: "SUG1", name: "سكر الأمل 1 كيلو" }, { id: "i2", code: "RICE5", name: "أرز بسمتي 5 كيلو" }, { id: "i3", code: "OIL2", name: "زيت فول 2 لتر" },
  { id: "i4", code: "MLK1", name: "لبن بودرة 400 جرام" }, { id: "i5", code: "TEA", name: "شاي سائب" }, { id: "i6", code: "FLR25", name: "دقيق 25 كيلو" },
  { id: "i7", code: "LNT1", name: "عدس أحمر 1 كيلو" }, { id: "i8", code: "SOAP", name: "صابون غسيل" },
];
const it = (i: number) => ({ item_id: ITEMS[i].id, code: ITEMS[i].code, name_ar: ITEMS[i].name });

const RAW: Record<InventoryReport, unknown> = {
  balances: { truncated: false, next: null, rows: [
    { ...it(0), warehouse_id: "w1", warehouse_code: "MAIN", warehouse_name: "المخزن الرئيسي", batch_id: null, batch_no: null, expiry_date: null, qty: 264, base_unit: "حبة", display_unit: "كرتونة", display_qty: 11, reserved: 192, available: 72 },
    { ...it(0), warehouse_id: "w3", warehouse_code: "KH", warehouse_name: "مخزن الخرطوم", batch_id: null, batch_no: null, expiry_date: null, qty: 30, base_unit: "حبة", display_unit: "كرتونة", display_qty: 1.25 },
    { ...it(1), warehouse_id: "w1", warehouse_code: "MAIN", warehouse_name: "المخزن الرئيسي", batch_id: null, batch_no: null, expiry_date: null, qty: 40, base_unit: "حبة", display_unit: "حبة", display_qty: 40 },
    { ...it(3), warehouse_id: "w1", warehouse_code: "MAIN", warehouse_name: "المخزن الرئيسي", batch_id: "b1", batch_no: "LB-2611", expiry_date: "2027-03-31", qty: 60, base_unit: "حبة", display_unit: "كرتونة", display_qty: 2.5 },
    { ...it(3), warehouse_id: "w1", warehouse_code: "MAIN", warehouse_name: "المخزن الرئيسي", batch_id: "b2", batch_no: "LB-2702", expiry_date: "2027-08-31", qty: 24, base_unit: "حبة", display_unit: "كرتونة", display_qty: 1 },
    { ...it(4), warehouse_id: "w1", warehouse_code: "MAIN", warehouse_name: "المخزن الرئيسي", batch_id: null, batch_no: null, expiry_date: null, qty: 18.75, base_unit: "كيلو", display_unit: "كيلو", display_qty: 18.75 },
  ] },
  valuation: { exact: true, truncated: false, next: null, rows: [
    { ...it(0), qty: 294, avg_cost_base: 1104.1667, value: 324625 }, { ...it(1), qty: 40, avg_cost_base: 8200, value: 328000 },
    { ...it(3), qty: 84, avg_cost_base: 1850, value: 155400 }, { ...it(4), qty: 18.75, avg_cost_base: 6400, value: 120000 },
  ], totals: { value: 928025, items: 4, in_transit_value: 26500 } },
  "item-card": { item: { id: "i1", code: "SUG1", name_ar: "سكر الأمل 1 كيلو", base_unit: "حبة" }, from: "2026-01-01", to: "2026-12-04", opening: { qty: 0 }, cost_visible: true,
    truncated: false, next: null, totals: { in: 360, out: 66, closing: 294 }, rows: [
      { move_id: "m1", move_date: "2026-01-01T07:00:00Z", created_at: "x", move_type: "opening", warehouse_code: "MAIN", batch_no: null, qty: 240, balance: 240, source_type: "opening_stock", source_id: "s",
        unit_cost_base: 1104.1667, cost_amount: 265000, cost_diff_amount: 0, rounding_amount: 0 },
      { move_id: "m2", move_date: "2026-11-20T09:30:00Z", created_at: "x", move_type: "transfer_out", warehouse_code: "MAIN", batch_no: null, qty: -24, balance: 216, source_type: "stock_transfer", source_id: "s",
        unit_cost_base: 1104.1667, cost_amount: -26500, cost_diff_amount: 0, rounding_amount: 0 },
      { move_id: "m3", move_date: "2026-11-21T08:10:00Z", created_at: "x", move_type: "transfer_in", warehouse_code: "KH", batch_no: null, qty: 24, balance: 240, source_type: "stock_transfer", source_id: "s",
        unit_cost_base: 1104.1667, cost_amount: 26500, cost_diff_amount: 0, rounding_amount: 0 },
      { move_id: "m4", move_date: "2026-12-01T12:00:00Z", created_at: "x", move_type: "count_adjust", warehouse_code: "MAIN", batch_no: null, qty: -6, balance: 234, source_type: "stock_count", source_id: "s",
        unit_cost_base: 1104.1667, cost_amount: -6625, cost_diff_amount: 0, rounding_amount: 0 },
      { move_id: "m5", move_date: "2026-12-02T10:00:00Z", created_at: "x", move_type: "write_off", warehouse_code: "MAIN", batch_no: null, qty: -36, balance: 198, source_type: "stock_adjustment", source_id: "s",
        unit_cost_base: 1104.1667, cost_amount: -39750, cost_diff_amount: 0, rounding_amount: 0.01 },
      { move_id: "m6", move_date: "2026-12-03T10:00:00Z", created_at: "x", move_type: "opening", warehouse_code: "KH", batch_no: null, qty: 96, balance: 294, source_type: "opening_stock", source_id: "s",
        unit_cost_base: 1104.1667, cost_amount: 106000, cost_diff_amount: 0, rounding_amount: 0 },
    ] },
  "low-stock": { item_level: true, truncated: false, rows: [
    { ...it(2), level: "item", warehouse_code: null, min_stock: 48, qty: 12, shortage: 36 },
    { ...it(6), level: "item", warehouse_code: null, min_stock: 100, qty: 0, shortage: 100 },
    { ...it(0), level: "warehouse", warehouse_code: "KH", min_stock: 60, qty: 30, shortage: 30 },
  ] },
  expiry: { days: null, truncated: false, rows: [
    { ...it(3), batch_id: "b0", batch_no: "LB-2510", warehouse_code: "MAIN", qty: 6, expiry_date: "2026-11-30", status: "expired", days_left: -4 },
    { ...it(3), batch_id: "b1", batch_no: "LB-2611", warehouse_code: "MAIN", qty: 60, expiry_date: "2026-12-20", status: "near", days_left: 16 },
    { ...it(5), batch_id: "b3", batch_no: "FL-1203", warehouse_code: "KH", qty: 15, expiry_date: "2026-12-31", status: "near", days_left: 27 },
  ] },
  "negative-stock": { truncated: false, rows: [
    { ...it(7), warehouse_code: "MAIN", batch_no: null, qty: -3, warehouse_qty: -3 },
    { ...it(3), warehouse_code: "KH", batch_no: "LB-2702", qty: -2, warehouse_qty: 10 },
  ] },
  "in-transit": { truncated: false, transfers: [
    { id: "t1", number: "TRF-MAIN-14", source_warehouse_code: "MAIN", dest_warehouse_code: "KH", sent_at: "2026-12-02T10:05:00Z", days_in_transit: 2,
      lines: [{ code: "SUG1", name_ar: "سكر الأمل 1 كيلو", batch_no: null, base_qty: 24 }, { code: "MLK1", name_ar: "لبن بودرة 400 جرام", batch_no: "LB-2611", base_qty: 12 }] },
    { id: "t2", number: "TRF-MAIN-15", source_warehouse_code: "MAIN", dest_warehouse_code: "KH", sent_at: "2026-12-03T16:40:00Z", days_in_transit: 1,
      lines: [{ code: "RICE5", name_ar: "أرز بسمتي 5 كيلو", batch_no: null, base_qty: 10 }] },
  ], items: [{ code: "MLK1", name_ar: "لبن بودرة 400 جرام", qty: 12 }, { code: "RICE5", name_ar: "أرز بسمتي 5 كيلو", qty: 10 }, { code: "SUG1", name_ar: "سكر الأمل 1 كيلو", qty: 24 }] },
  "slow-moving": { days: 90, truncated: false, rows: [
    { ...it(5), qty: 15, last_sale_date: null, days_since: null }, { ...it(7), qty: 40, last_sale_date: null, days_since: null },
    { ...it(2), qty: 12, last_sale_date: "2026-07-14", days_since: 143 },
  ] },
  "count-differences": { from: "2026-01-01", to: "2026-12-04", truncated: false, rows: [
    { count_id: "c1", number: "CNT-MAIN-000006", posted_at: "2026-12-01T12:00:00Z", warehouse_code: "MAIN", ...it(0), batch_no: null, book_qty: 240, moves_after_qty: 0, counted_qty: 234, diff_qty: -6, status: "loss",
      value: -6625, cost_diff_amount: 0, rounding_amount: 0 },
    { count_id: "c1", number: "CNT-MAIN-000006", posted_at: "2026-12-01T12:00:00Z", warehouse_code: "MAIN", ...it(1), batch_no: null, book_qty: 38, moves_after_qty: 0, counted_qty: 40, diff_qty: 2, status: "gain",
      value: 16400, cost_diff_amount: 0, rounding_amount: 0 },
    { count_id: "c1", number: "CNT-MAIN-000006", posted_at: "2026-12-01T12:00:00Z", warehouse_code: "MAIN", ...it(3), batch_no: "LB-2611", book_qty: 62, moves_after_qty: -1, counted_qty: 60, diff_qty: -1, status: "loss",
      value: -1850, cost_diff_amount: 0, rounding_amount: 0 },
  ], totals: { lines: 3, gains: 1, losses: 2, gain_value: 16400, loss_value: -8475, net_value: 7925 } },
  "write-offs": { from: "2026-01-01", to: "2026-12-04", truncated: false, rows: [
    { move_id: "w1", date: "2026-11-28", number: "ADJ-MAIN-11", kind: "write_off", reason: "expired", ...it(3), warehouse_code: "MAIN", batch_no: "LB-2510", qty: 6, pair_move_id: null, pair_number: null, value: 11100 },
    { move_id: "w2", date: "2026-12-02", number: "ADJ-MAIN-12", kind: "write_off", reason: "damaged", ...it(0), warehouse_code: "MAIN", batch_no: null, qty: 36, pair_move_id: "w3", pair_number: "ADR-MAIN-1", value: 39750 },
    { move_id: "w3", date: "2026-12-03", number: "ADR-MAIN-1", kind: "reversal", reason: "damaged", ...it(0), warehouse_code: "MAIN", batch_no: null, qty: 36, pair_move_id: "w2", pair_number: "ADJ-MAIN-12", value: -39750 },
  ], totals: { written_off: 2, reversed: 1, value: 11100, by_reason: [
    { reason: "damaged", written_off: 1, reversed: 1, value: 0 }, { reason: "expired", written_off: 1, reversed: 0, value: 11100 } ] } },
};

const COST_KEYS = ["value", "avg_cost_base", "unit_cost_base", "cost_amount", "cost_diff_amount", "rounding_amount", "gain_value", "loss_value", "net_value", "in_transit_value"];
/** What the RPC answers a member without inventory.cost.view: every cost key removed (not nulled), cost_visible false. */
function stripCost(v: unknown): unknown {
  if (Array.isArray(v)) return v.map(stripCost);
  if (v && typeof v === "object") {
    return Object.fromEntries(Object.entries(v as Record<string, unknown>).filter(([k]) => !COST_KEYS.includes(k)).map(([k, x]) => [k, k === "cost_visible" ? false : stripCost(x)]));
  }
  return v;
}

/** The sample answer of a report: `cost` as a holder of inventory.cost.view; `state` empty (no rows) or capped (the RPC's cap reached). */
export function sampleReport(kind: InventoryReport, o: { cost: boolean; state?: "empty" | "capped"; warehouse?: string }): unknown {
  let raw = JSON.parse(JSON.stringify(RAW[kind])) as Record<string, unknown>;
  // a member limited to one branch: the RPC answers for his warehouses only. A sample whose rows are all elsewhere is shown as the
  // same rows in HIS warehouse (minor 16: the preview never shows another branch's warehouse to him), so the layout is still seen
  if (o.warehouse && Array.isArray(raw.rows)) {
    const rows = raw.rows as Record<string, unknown>[];
    const mine = rows.filter((r) => !("warehouse_code" in r) || r.warehouse_code === o.warehouse);
    raw.rows = mine.length ? mine : rows.map((r) => ({ ...r, warehouse_code: o.warehouse }));
  }
  if (o.state === "empty") {
    raw = { ...raw, rows: [], transfers: [], items: [], truncated: false, next: null };
    // an empty answer has empty totals too (the RPC's sums over nothing)
    if (raw.totals && typeof raw.totals === "object") {
      const t = raw.totals as Record<string, unknown>;
      raw.totals = Object.fromEntries(Object.entries(t).map(([k, v]) => [k, Array.isArray(v) ? [] : typeof v === "number" ? 0 : v]));
    }
    if (raw.opening && typeof raw.opening === "object") raw.opening = { qty: 0 };
  }
  if (o.state === "capped") {
    const rows = Array.isArray(raw.rows) ? (raw.rows as Record<string, unknown>[]) : [];
    const many = Array.from({ length: 40 }, (_, i) => ({ ...rows[i % rows.length], move_id: `cap-${i}`, item_id: `cap-${i}`, count_id: `cap-${i}`, batch_id: `cap-${i}` }));
    raw = { ...raw, rows: rows.length ? many : rows, truncated: true, next: rows.length ? { code: "SUG1", warehouse_code: "MAIN", batch_no: "", move_date: "2026-12-03T10:00:00Z", created_at: "2026-12-03T10:00:00Z", id: "00000000-0000-4000-8000-000000000001" } : null };
  }
  return o.cost ? raw : stripCost(raw);
}
