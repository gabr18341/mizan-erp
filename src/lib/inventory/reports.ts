// The ten inventory reports of migration 11 (TRD 03 §5.9): one typed definition per report, the URL filters <-> the RPC filters, and the
// mapping of an RPC answer to what a page and a CSV show. Pure and server/client-safe (no decimal.js, no zod).
//
// Cost confidentiality (owner decision): a cost value, key or label exists in a view only when `costView` is true AND the RPC returned it
// (the RPCs drop the keys for a member without inventory.cost.view); the cost-only report (valuation) is not even asked for then.

import { csvFileName as csvFileNameOf, csvText } from "@/lib/export/csv";

export const INVENTORY_REPORTS = [
  "balances", "valuation", "item-card", "low-stock", "expiry", "negative-stock", "in-transit", "slow-moving", "count-differences", "write-offs",
] as const;
export type InventoryReport = (typeof INVENTORY_REPORTS)[number];
export const isInventoryReport = (v: string): v is InventoryReport => (INVENTORY_REPORTS as readonly string[]).includes(v);

export type FilterKey = "warehouse" | "category" | "brand" | "item" | "from" | "to" | "days" | "reason" | "zero";
export type ReportRpc =
  | "report_stock_balances" | "report_stock_valuation" | "report_item_card" | "report_low_stock" | "report_expiry" | "report_negative_stock"
  | "report_goods_in_transit" | "report_slow_moving" | "report_count_differences" | "report_write_offs";

export type ReportDef = {
  rpc: ReportRpc;
  /** The filters the RPC accepts besides the branch (which always comes from the shell's ?branch=, R42). */
  filters: FilterKey[];
  /** none: quantities only; mixed: cost columns only for inventory.cost.view; only: refused without it (not listed, not asked). */
  cost: "none" | "mixed" | "only";
  /** keyset paging with `after` (the RPC's `next`) */
  paged: boolean;
  itemRequired?: boolean;
};

export const REPORT_DEFS: Record<InventoryReport, ReportDef> = {
  balances: { rpc: "report_stock_balances", filters: ["warehouse", "category", "brand", "item", "zero"], cost: "none", paged: true },
  valuation: { rpc: "report_stock_valuation", filters: ["warehouse", "category", "brand", "item"], cost: "only", paged: true },
  "item-card": { rpc: "report_item_card", filters: ["item", "warehouse", "from", "to"], cost: "mixed", paged: true, itemRequired: true },
  "low-stock": { rpc: "report_low_stock", filters: ["warehouse", "category", "brand", "item"], cost: "none", paged: false },
  expiry: { rpc: "report_expiry", filters: ["warehouse", "category", "brand", "item", "days"], cost: "none", paged: false },
  "negative-stock": { rpc: "report_negative_stock", filters: ["warehouse", "category", "brand", "item"], cost: "none", paged: false },
  "in-transit": { rpc: "report_goods_in_transit", filters: ["warehouse"], cost: "none", paged: false },
  "slow-moving": { rpc: "report_slow_moving", filters: ["warehouse", "category", "brand", "item", "days"], cost: "none", paged: false },
  "count-differences": { rpc: "report_count_differences", filters: ["warehouse", "category", "brand", "item", "from", "to"], cost: "mixed", paged: false },
  "write-offs": { rpc: "report_write_offs", filters: ["warehouse", "category", "brand", "item", "from", "to", "reason"], cost: "mixed", paged: false },
};

/** The reports a member is offered: the cost-only one is not listed without inventory.cost.view. */
export const reportsFor = (costView: boolean): InventoryReport[] => INVENTORY_REPORTS.filter((k) => costView || REPORT_DEFS[k].cost !== "only");

/** Rows per page on screen (paged reports) and per answer (exception lists); the CSV of a paged report follows the pages up to the cap. */
export const SCREEN_LIMIT = 500;
export const LIST_LIMIT = 1000;
export const CSV_LIST_LIMIT = 5000;
export const CSV_ROWS_CAP = 20000;
export const WRITE_OFF_REASONS = ["expired", "damaged", "lost", "other"] as const;

// ------------------------------------------------------------------------------------------------ URL filters
type Sp = URLSearchParams | Record<string, string | string[] | undefined>;
const one = (sp: Sp, k: string): string | undefined => {
  const v = sp instanceof URLSearchParams ? sp.get(k) ?? undefined : Array.isArray(sp[k]) ? (sp[k] as string[])[0] : (sp[k] as string | undefined);
  const t = v?.trim();
  return t ? t : undefined;
};
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DIGITS: Record<string, string> = Object.fromEntries([..."٠١٢٣٤٥٦٧٨٩"].map((d, i) => [d, String(i)]).concat([..."۰۱۲۳۴۵۶۷۸۹"].map((d, i) => [d, String(i)])));
const latin = (s: string) => s.replace(/[٠-٩۰-۹]/g, (d) => DIGITS[d]);
const real = (y: number, m: number, d: number) => { const x = new Date(Date.UTC(y, m - 1, d)); return x.getUTCFullYear() === y && x.getUTCMonth() === m - 1 && x.getUTCDate() === d; };

/** A date of a filter: ISO yyyy-mm-dd, or day/month/year as typed in the field (a GET form submitted before JavaScript). */
export function filterDate(v: string | undefined): string | null | undefined {
  if (v === undefined) return undefined;
  const s = latin(v).replace(/[\s‎‏؜]/g, "");
  let m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  if (m && real(+m[1], +m[2], +m[3])) return `${m[1]}-${m[2]}-${m[3]}`;
  m = /^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$/.exec(s);
  if (m && real(+m[3], +m[2], +m[1])) return `${m[3]}-${m[2].padStart(2, "0")}-${m[1].padStart(2, "0")}`;
  return null;
}

/** The from/to of a GET filter. */
export type FilterPeriod = {
  /** the ISO days asked for */
  from?: string; to?: string;
  /** the text of a side that is not a date, shown again in its field */
  refused: { from?: string; to?: string };
  /** what a link of the page carries on: the ISO day, or the refused text (never dropped: the next page refuses it again) */
  params: Record<string, string>;
  /** the start is after the end */
  inverted: boolean;
  /** a side is refused or the two are back to front: the page reads nothing for this period */
  blocked: boolean;
};

export function filterPeriod(sp: Sp): FilterPeriod {
  const p: FilterPeriod = { refused: {}, params: {}, inverted: false, blocked: false };
  for (const k of ["from", "to"] as const) {
    const v = one(sp, k);
    const d = filterDate(v);
    if (d === null) p.params[k] = p.refused[k] = v as string;
    else if (d) p.params[k] = p[k] = d;
  }
  p.inverted = !!p.from && !!p.to && p.from > p.to;
  p.blocked = p.inverted || Object.keys(p.refused).length > 0;
  return p;
}

/** What the URL asks for, as the screen keeps it (the GET form's state). `errors`: field -> code, nothing is sent for a bad field. */
export type ReportQuery = {
  warehouseId?: string; categoryId?: string; brand?: string; itemCode?: string; from?: string; to?: string; days?: number; reason?: string; zero?: boolean;
  /**
   * T007 Task 6 fix 1: the same code with Arabic-Indic / Persian digits made Latin, only when that differs from `itemCode`. Item codes
   * are stored as typed, so the code as given (a link from the item page) is looked up first and this one only when it finds nothing
   * (a code typed by hand on an Arabic keypad).
   */
  itemCodeLatin?: string;
  /** the keyset of the page asked for (the RPC validates it) */
  after?: unknown;
};

export function queryFromSearch(kind: InventoryReport, sp: Sp): { query: ReportQuery; errors: Record<string, "invalid">; raw: Record<string, string> } {
  const def = REPORT_DEFS[kind];
  const has = (k: FilterKey) => def.filters.includes(k);
  const q: ReportQuery = {};
  const errors: Record<string, "invalid"> = {};
  const id = (key: "warehouse" | "category", out: "warehouseId" | "categoryId") => {
    const v = one(sp, key);
    if (!has(key) || v === undefined) return;
    if (UUID.test(v)) q[out] = v.toLowerCase(); else errors[key] = "invalid";
  };
  id("warehouse", "warehouseId");
  id("category", "categoryId");
  if (has("brand")) {
    const v = one(sp, "brand");
    if (v !== undefined) { if (v.length <= 100) q.brand = v; else errors.brand = "invalid"; }
  }
  if (has("item")) {
    const v = one(sp, "item");
    if (v) {
      q.itemCode = v.slice(0, 60);
      const l = latin(q.itemCode);
      if (l !== q.itemCode) q.itemCodeLatin = l;
    }
  }
  for (const k of ["from", "to"] as const) {
    if (!has(k)) continue;
    const d = filterDate(one(sp, k));
    if (d === null) errors[k] = "invalid"; else if (d) q[k] = d;
  }
  if (has("days")) {
    const v = one(sp, "days");
    if (v !== undefined) {
      const n = /^\d{1,4}$/.test(latin(v)) ? Number(latin(v)) : NaN;
      const min = kind === "slow-moving" ? 1 : 0;
      if (Number.isInteger(n) && n >= min && n <= 3650) q.days = n; else errors.days = "invalid";
    }
  }
  if (has("reason")) {
    const v = one(sp, "reason");
    if (v !== undefined) { if ((WRITE_OFF_REASONS as readonly string[]).includes(v)) q.reason = v; else errors.reason = "invalid"; }
  }
  if (has("zero")) q.zero = one(sp, "zero") === "1";
  if (def.paged) {
    const v = one(sp, "after");
    if (v !== undefined) {
      const after = decodeAfter(v);
      if (after === null) errors.after = "invalid"; else q.after = after;
    }
  }
  // the text of every refused value, so its field shows it again with the error (never sent anywhere)
  const raw: Record<string, string> = {};
  for (const k of Object.keys(errors)) { const v = one(sp, k); if (v !== undefined) raw[k] = v; }
  return { query: q, errors, raw };
}

/**
 * A well-formed warehouse or category id must also be one of the choices the page loaded (I2): a warehouse of the current branch's list
 * (any visible warehouse when no branch is chosen), a category of the company's. Refused ids are never sent to the RPC. A list that was
 * not loaded (null: the report has no such filter, or it is not read at all) checks nothing.
 */
export function checkChoices(
  q: ReportQuery,
  lists: { warehouses: readonly { id: string; branchId: string }[] | null; categories: readonly { id: string }[] | null; branchId: string | null },
): Record<string, "not_in_list"> {
  const errors: Record<string, "not_in_list"> = {};
  if (q.warehouseId && lists.warehouses && !lists.warehouses.some((w) => w.id === q.warehouseId && (!lists.branchId || w.branchId === lists.branchId))) errors.warehouse = "not_in_list";
  if (q.categoryId && lists.categories && !lists.categories.some((c) => c.id === q.categoryId)) errors.category = "not_in_list";
  return errors;
}

/** The p_filters of the RPC: only the keys the report has (an unknown key is an error there). */
export function rpcFilters(kind: InventoryReport, q: ReportQuery, ctx: { branchId: string | null; itemId?: string; limit: number }): Record<string, unknown> {
  const def = REPORT_DEFS[kind];
  const f: Record<string, unknown> = { limit: ctx.limit };
  if (ctx.branchId) f.branch_ids = [ctx.branchId];
  if (q.warehouseId) f.warehouse_ids = [q.warehouseId];
  if (def.filters.includes("category") && q.categoryId) f.category_id = q.categoryId;
  if (def.filters.includes("brand") && q.brand) f.brand = q.brand;
  if (def.filters.includes("item") && ctx.itemId) f.item_id = ctx.itemId;
  if (q.from) f.from = q.from;
  if (q.to) f.to = q.to;
  if (q.days !== undefined) f.days = q.days;
  if (q.reason) f.reason = q.reason;
  if (def.filters.includes("zero") && q.zero) f.include_zero = true;
  if (def.paged && q.after !== undefined) f.after = q.after;
  return f;
}

/** The `next` of a page as one URL parameter (base64url of its JSON); null when it is not one. Without Node's Buffer: named here, it came whole (7 KB) into the pages that receive and deliver. */
export function encodeAfter(next: unknown): string {
  const b64 = btoa(Array.from(new TextEncoder().encode(JSON.stringify(next)), (b) => String.fromCharCode(b)).join(""));
  return b64.replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
export function decodeAfter(v: string): unknown | null {
  if (!/^[A-Za-z0-9_-]{1,2000}$/.test(v)) return null;
  try {
    const b64 = v.replace(/-/g, "+").replace(/_/g, "/");
    const json = new TextDecoder().decode(Uint8Array.from(atob(b64), (c) => c.charCodeAt(0)));
    const o = JSON.parse(json) as unknown;
    return o && typeof o === "object" && !Array.isArray(o) ? o : null;
  } catch {
    return null;
  }
}

/** The query string of a report (the filters as the URL keeps them), plus extra keys; `drop` removes keys (the page's `after`). */
export function searchOf(sp: Sp, extra: Record<string, string> = {}, drop: string[] = []): string {
  const out = new URLSearchParams();
  const entries: [string, string][] = sp instanceof URLSearchParams ? [...sp.entries()]
    : Object.entries(sp).flatMap(([k, v]) => (v === undefined ? [] : (Array.isArray(v) ? v : [v]).map((x) => [k, x] as [string, string])));
  for (const [k, v] of entries) if (!drop.includes(k) && !(k in extra) && v !== "") out.append(k, v);
  for (const [k, v] of Object.entries(extra)) out.set(k, v);
  return out.toString();
}

// ------------------------------------------------------------------------------------------------ the answers
const str = (v: unknown): string | null => (v === null || v === undefined ? null : plainNum(v));
/** A numeric of the API (number or text) as plain decimal text without trailing zeros. */
export function plainNum(v: unknown): string {
  if (typeof v === "number") return trimZeros(Number.isInteger(v) ? String(v) : v.toFixed(10));
  const s = String(v);
  return /^-?\d+(\.\d+)?$/.test(s) ? trimZeros(s) : s;
}
const trimZeros = (s: string) => (s.includes(".") ? s.replace(/0+$/, "").replace(/\.$/, "") : s);
const txt = (v: unknown): string => (v === null || v === undefined ? "" : String(v));
const arr = (v: unknown): Record<string, unknown>[] => (Array.isArray(v) ? (v as Record<string, unknown>[]) : []);
const has = (o: Record<string, unknown>, k: string) => Object.prototype.hasOwnProperty.call(o, k);

export type BalanceRow = { key: string; code: string; name: string; warehouse: string; batch: string | null; expiry: string | null; qty: string; baseUnit: string; displayQty: string; displayUnit: string;
  /** T012: of the item in the warehouse, the same on the rows of its batches */ reserved: string; available: string };
export type ValuationRow = { key: string; code: string; name: string; qty: string; reserved: string; available: string; avgCost: string; value: string };
export type CardRow = { key: string; date: string; moveType: string; warehouse: string; batch: string | null; qty: string; balance: string; sourceType: string; sourceId: string;
  cost?: { unitCost: string | null; amount: string | null; diff: string | null; rounding: string | null } };
export type LowRow = { key: string; code: string; name: string; level: "item" | "warehouse"; warehouse: string | null; min: string; qty: string; shortage: string };
export type ExpiryRow = { key: string; code: string; name: string; batch: string; warehouse: string; qty: string; expiry: string; status: "expired" | "near"; daysLeft: number };
export type NegativeRow = { key: string; code: string; name: string; warehouse: string; batch: string | null; qty: string; warehouseQty: string; reserved: string; available: string };
export type TransitRow = { key: string; number: string; from: string; to: string; sentAt: string; days: number; lines: { code: string; name: string; batch: string | null; qty: string }[] };
export type SlowRow = { key: string; code: string; name: string; qty: string; lastSale: string | null; daysSince: number | null };
export type CountDiffRow = { key: string; number: string; postedAt: string; warehouse: string; code: string; name: string; batch: string | null; book: string; movesAfter: string;
  counted: string; diff: string; status: "gain" | "loss"; cost?: { value: string; diff: string; rounding: string } };
export type WriteOffRow = { key: string; date: string; number: string; kind: "write_off" | "reversal"; reason: string; code: string; name: string; warehouse: string;
  batch: string | null; qty: string; pairNumber: string | null; value?: string };

export type ReportView =
  | { kind: "balances"; rows: BalanceRow[]; truncated: boolean; next: unknown }
  | { kind: "valuation"; rows: ValuationRow[]; truncated: boolean; next: unknown; exact: boolean; totals: { value: string; items: number; inTransit: string | null; /** T012: sold and not delivered: outside the value */ reserved: string | null; /** T013: bought, not arrived: on an account of its own, outside the value */ purchases: string | null } }
  | { kind: "item-card"; item: { code: string; name: string; baseUnit: string }; from: string; to: string; opening: string; /** T012: the balance of this moment */ now: { physical: string; reserved: string; available: string } | null; rows: CardRow[];
      totals: { in: string; out: string; closing: string }; costVisible: boolean; truncated: boolean; next: unknown;
      /** T013 PR 5b: changes of the item's value without a move; only who sees costs has any, on the first page */ changes: ValueChange[] }
  | { kind: "low-stock"; itemLevel: boolean; rows: LowRow[]; truncated: boolean }
  | { kind: "expiry"; days: number | null; rows: ExpiryRow[]; truncated: boolean }
  | { kind: "negative-stock"; rows: NegativeRow[]; truncated: boolean }
  | { kind: "in-transit"; rows: TransitRow[]; items: { code: string; name: string; qty: string }[]; truncated: boolean }
  | { kind: "slow-moving"; days: number; rows: SlowRow[]; truncated: boolean }
  | { kind: "count-differences"; from: string; to: string; rows: CountDiffRow[]; totals: { lines: number; gains: number; losses: number; gainValue?: string; lossValue?: string; netValue?: string };
      truncated: boolean; costVisible: boolean }
  | { kind: "write-offs"; from: string; to: string; rows: WriteOffRow[]; totals: { writtenOff: number; reversed: number; value?: string;
      byReason: { reason: string; writtenOff: number; reversed: number; value?: string }[] }; truncated: boolean; costVisible: boolean };

/** A change of an item's cost that no move made (T013 PR 5b). `number` and the ids only for who reads purchases. */
export type ValueChange = { date: string; sourceType: string; undo: boolean; amount: string; avgBefore: string; avgAfter: string; number: string | null; sourceId: string | null; invoiceId: string | null };
/** What a change says: the key of its words (inventoryCost.reports.change.<key>); a source the app does not know is «تغيّرت التكلفة». */
export const changeWord = (c: Pick<ValueChange, "sourceType" | "undo">) =>
  c.sourceType === "expense_distribution" ? (c.undo ? "expense_distribution_undo" : "expense_distribution") : c.sourceType === "purchase_claim" ? (c.undo ? "purchase_claim_undo" : "purchase_claim") : c.sourceType === "purchase_return" && !c.undo ? "purchase_return" : "other";

/** The page of the document behind a change, for who was given its ids; a distribution has none of its own and stands on its purchase's. */
export const changeHref = (companyId: string, c: ValueChange): string | null => (!c.sourceId ? null : c.sourceType === "purchase_claim" ? `/${companyId}/purchases/claims/${c.sourceId}` : c.sourceType === "purchase_return" ? `/${companyId}/purchases/returns/${c.sourceId}`
  : c.invoiceId ? `/${companyId}/purchases/invoices/${c.invoiceId}` : null);

/** Maps an RPC answer to the view; cost fields are taken only when `costView` AND present (never invented, never shown as zero). */
export function toView(kind: InventoryReport, raw: unknown, costView: boolean): ReportView {
  const d = (raw ?? {}) as Record<string, unknown>;
  const truncated = d.truncated === true;
  const rows = arr(d.rows);
  switch (kind) {
    case "balances":
      return { kind, truncated, next: d.next ?? null, rows: rows.map((r, i) => ({
        key: `${txt(r.item_id)}:${txt(r.warehouse_id)}:${txt(r.batch_id)}:${i}`, code: txt(r.code), name: txt(r.name_ar), warehouse: txt(r.warehouse_code),
        batch: r.batch_no ? txt(r.batch_no) : null, expiry: r.expiry_date ? txt(r.expiry_date) : null, qty: plainNum(r.qty), baseUnit: txt(r.base_unit),
        displayQty: plainNum(r.display_qty), displayUnit: txt(r.display_unit), reserved: plainNum(r.reserved ?? 0), available: plainNum(r.available ?? r.qty) })) };
    case "valuation": {
      const t = (d.totals ?? {}) as Record<string, unknown>;
      return { kind, truncated, next: d.next ?? null, exact: d.exact === true,
        rows: costView ? rows.map((r) => ({ key: txt(r.item_id), code: txt(r.code), name: txt(r.name_ar), qty: plainNum(r.qty), reserved: plainNum(r.reserved ?? 0), available: plainNum(r.available ?? r.qty), avgCost: plainNum(r.avg_cost_base), value: plainNum(r.value) })) : [],
        totals: { value: costView ? plainNum(t.value ?? 0) : "", items: Number(t.items ?? 0), inTransit: costView && has(t, "in_transit_value") ? plainNum(t.in_transit_value) : null,
          reserved: costView && has(t, "reserved_value") ? plainNum(t.reserved_value) : null, purchases: costView && has(t, "purchases_in_transit_value") ? plainNum(t.purchases_in_transit_value) : null } };
    }
    case "item-card": {
      const it = (d.item ?? {}) as Record<string, unknown>;
      const tt = (d.totals ?? {}) as Record<string, unknown>;
      const costVisible = costView && d.cost_visible === true;
      const now = d.now ? (d.now as Record<string, unknown>) : null;
      return { kind, truncated, next: d.next ?? null, costVisible, from: txt(d.from), to: txt(d.to), opening: plainNum(((d.opening ?? {}) as Record<string, unknown>).qty ?? 0),
        now: now && { physical: plainNum(now.physical ?? 0), reserved: plainNum(now.reserved ?? 0), available: plainNum(now.available ?? 0) },
        item: { code: txt(it.code), name: txt(it.name_ar), baseUnit: txt(it.base_unit) },
        totals: { in: plainNum(tt.in ?? 0), out: plainNum(tt.out ?? 0), closing: plainNum(tt.closing ?? 0) },
        changes: costVisible ? arr(d.value_changes).map((c) => ({ date: txt(c.date), sourceType: txt(c.source_type), undo: c.undo === true, amount: plainNum(c.amount), avgBefore: plainNum(c.avg_before), avgAfter: plainNum(c.avg_after),
          number: str(c.number), sourceId: str(c.source_id), invoiceId: str(c.invoice_id) })) : [],
        rows: rows.map((r) => ({ key: txt(r.move_id), date: txt(r.move_date), moveType: txt(r.move_type), warehouse: txt(r.warehouse_code), batch: r.batch_no ? txt(r.batch_no) : null,
          qty: plainNum(r.qty), balance: plainNum(r.balance), sourceType: txt(r.source_type), sourceId: txt(r.source_id),
          ...(costVisible && has(r, "cost_amount") ? { cost: { unitCost: str(r.unit_cost_base), amount: str(r.cost_amount), diff: str(r.cost_diff_amount), rounding: str(r.rounding_amount) } } : {}) })) };
    }
    case "low-stock":
      return { kind, truncated, itemLevel: d.item_level === true, rows: rows.map((r, i) => ({ key: `${txt(r.item_id)}:${txt(r.level)}:${txt(r.warehouse_code)}:${i}`, code: txt(r.code), name: txt(r.name_ar),
        level: r.level === "warehouse" ? "warehouse" : "item", warehouse: r.warehouse_code ? txt(r.warehouse_code) : null, min: plainNum(r.min_stock), qty: plainNum(r.qty), shortage: plainNum(r.shortage) })) };
    case "expiry":
      return { kind, truncated, days: typeof d.days === "number" ? d.days : null, rows: rows.map((r, i) => ({ key: `${txt(r.batch_id)}:${txt(r.warehouse_code)}:${i}`, code: txt(r.code), name: txt(r.name_ar),
        batch: txt(r.batch_no), warehouse: txt(r.warehouse_code), qty: plainNum(r.qty), expiry: txt(r.expiry_date), status: r.status === "expired" ? "expired" : "near", daysLeft: Number(r.days_left ?? 0) })) };
    case "negative-stock":
      return { kind, truncated, rows: rows.map((r, i) => ({ key: `${txt(r.item_id)}:${txt(r.warehouse_code)}:${txt(r.batch_no)}:${i}`, code: txt(r.code), name: txt(r.name_ar),
        warehouse: txt(r.warehouse_code), batch: r.batch_no ? txt(r.batch_no) : null, qty: plainNum(r.qty), warehouseQty: plainNum(r.warehouse_qty), reserved: plainNum(r.reserved ?? 0), available: plainNum(r.available ?? r.warehouse_qty) })) };
    case "in-transit":
      return { kind, truncated, rows: arr(d.transfers).map((r) => ({ key: txt(r.id), number: txt(r.number), from: txt(r.source_warehouse_code), to: txt(r.dest_warehouse_code), sentAt: txt(r.sent_at),
        days: Number(r.days_in_transit ?? 0), lines: arr(r.lines).map((l) => ({ code: txt(l.code), name: txt(l.name_ar), batch: l.batch_no ? txt(l.batch_no) : null, qty: plainNum(l.base_qty) })) })),
        items: arr(d.items).map((x) => ({ code: txt(x.code), name: txt(x.name_ar), qty: plainNum(x.qty) })) };
    case "slow-moving":
      return { kind, truncated, days: Number(d.days ?? 90), rows: rows.map((r) => ({ key: txt(r.item_id), code: txt(r.code), name: txt(r.name_ar), qty: plainNum(r.qty),
        lastSale: r.last_sale_date ? txt(r.last_sale_date) : null, daysSince: typeof r.days_since === "number" ? r.days_since : null })) };
    case "count-differences": {
      const t = (d.totals ?? {}) as Record<string, unknown>;
      const costVisible = costView && has(t, "net_value");
      return { kind, truncated, costVisible, from: txt(d.from), to: txt(d.to),
        totals: { lines: Number(t.lines ?? 0), gains: Number(t.gains ?? 0), losses: Number(t.losses ?? 0),
          ...(costVisible ? { gainValue: plainNum(t.gain_value), lossValue: plainNum(t.loss_value), netValue: plainNum(t.net_value) } : {}) },
        rows: rows.map((r, i) => ({ key: `${txt(r.count_id)}:${txt(r.item_id)}:${txt(r.batch_no)}:${i}`, number: txt(r.number), postedAt: txt(r.posted_at), warehouse: txt(r.warehouse_code),
          code: txt(r.code), name: txt(r.name_ar), batch: r.batch_no ? txt(r.batch_no) : null, book: plainNum(r.book_qty), movesAfter: plainNum(r.moves_after_qty), counted: plainNum(r.counted_qty),
          diff: plainNum(r.diff_qty), status: r.status === "gain" ? "gain" : "loss",
          ...(costVisible && has(r, "value") ? { cost: { value: plainNum(r.value), diff: plainNum(r.cost_diff_amount ?? 0), rounding: plainNum(r.rounding_amount ?? 0) } } : {}) })) };
    }
    case "write-offs": {
      const t = (d.totals ?? {}) as Record<string, unknown>;
      const costVisible = costView && has(t, "value");
      return { kind, truncated, costVisible, from: txt(d.from), to: txt(d.to),
        totals: { writtenOff: Number(t.written_off ?? 0), reversed: Number(t.reversed ?? 0), ...(costVisible ? { value: plainNum(t.value) } : {}),
          byReason: arr(t.by_reason).map((b) => ({ reason: txt(b.reason), writtenOff: Number(b.written_off ?? 0), reversed: Number(b.reversed ?? 0), ...(costVisible && has(b, "value") ? { value: plainNum(b.value) } : {}) })) },
        rows: rows.map((r) => ({ key: txt(r.move_id), date: txt(r.date), number: txt(r.number), kind: r.kind === "reversal" ? "reversal" : "write_off", reason: txt(r.reason), code: txt(r.code),
          name: txt(r.name_ar), warehouse: txt(r.warehouse_code), batch: r.batch_no ? txt(r.batch_no) : null, qty: plainNum(r.qty), pairNumber: r.pair_number ? txt(r.pair_number) : null,
          ...(costVisible && has(r, "value") ? { value: plainNum(r.value) } : {}) })) };
    }
  }
}

/** The rows the view holds (the number shown against the cap). */
export const rowCount = (v: ReportView): number => v.rows.length;

// ------------------------------------------------------------------------------------------------ the CSV table
/** A column of the export: a label key (inventoryReports.columns.<key>, or inventoryCost.reports.<key> when `cost`). */
export type CsvColumn = { key: string; cost?: boolean };
export type CsvTable = { columns: CsvColumn[]; rows: (string | null)[][]; totals: (string | null)[][]; /** a second table under the first, with headings of its own */ under?: { columns: CsvColumn[]; rows: (string | null)[][] } };

/** Words of the cells that are codes in the data (move types, statuses, reasons, levels), already translated by the caller. */
export type CsvWords = { moveType: (t: string) => string; status: (s: string) => string; reason: (r: string) => string; level: (l: string) => string; kind: (k: string) => string; neverSold: string; /** what a change of the cost says (T013 PR 5b) */ change?: (c: ValueChange) => string;
  /** a count in words (inventoryReports.totals.<key> with {count}: «سطرا زيادة», «حركة عكس واحدة») */
  count: (key: "gains" | "losses" | "writtenOff" | "reversed", n: number) => string };

const day = (iso: string) => (iso ? `${iso.slice(8, 10)}/${iso.slice(5, 7)}/${iso.slice(0, 4)}` : "");

/** The whole report as a table: the same columns as the page; cost columns only when the view carries cost. Dates are day/month/year. */
export function toTable(v: ReportView, w: CsvWords, dayOf: (ts: string) => string): CsvTable {
  switch (v.kind) {
    case "balances":
      return { columns: ["code", "item", "warehouse", "batch", "expiry", "qty", "baseUnit", "displayQty", "displayUnit", "reserved", "available"].map((key) => ({ key })),
        rows: v.rows.map((r) => [r.code, r.name, r.warehouse, r.batch, r.expiry ? day(r.expiry) : null, r.qty, r.baseUnit, r.displayQty, r.displayUnit, r.reserved, r.available]), totals: [] };
    case "valuation":
      return { columns: [{ key: "code" }, { key: "item" }, { key: "qty" }, { key: "reserved" }, { key: "available" }, { key: "avgCost", cost: true }, { key: "value", cost: true }],
        rows: v.rows.map((r) => [r.code, r.name, r.qty, r.reserved, r.available, r.avgCost, r.value]),
        totals: [[null, null, null, null, null, null, v.totals.value]] };
    case "item-card": {
      const cost = v.costVisible;
      const columns: CsvColumn[] = [{ key: "date" }, { key: "moveType" }, { key: "warehouse" }, { key: "batch" }, { key: "qty" }, { key: "balance" },
        // the page's cost columns: the cost amount and the cost difference (minor 5)
        ...(cost ? [{ key: "costAmount", cost: true }, { key: "costDiff", cost: true }] : [])];
      const pad = cost ? [null, null] : [];
      return { columns, rows: v.rows.map((r) => [dayOf(r.date), w.moveType(r.moveType), r.warehouse, r.batch, r.qty, r.balance,
        ...(cost ? [r.cost?.amount ?? null, r.cost?.diff ?? null] : [])]),
        totals: [[null, w.kind("opening"), null, null, null, v.opening, ...pad], [null, w.kind("in"), null, null, v.totals.in, null, ...pad],
          [null, w.kind("out"), null, null, v.totals.out, null, ...pad], [null, w.kind("closing"), null, null, null, v.totals.closing, ...pad]],
        ...(v.changes.length > 0 ? { under: { columns: ["changeDate", "changeWhat", "changeAmount", "avgBefore", "avgAfter"].map((key) => ({ key, cost: true })), rows: v.changes.map((c) => [day(c.date), w.change?.(c) ?? "", c.amount, c.avgBefore, c.avgAfter]) } } : {}) };
    }
    case "low-stock":
      return { columns: ["code", "item", "level", "warehouse", "minStock", "qty", "shortage"].map((key) => ({ key })),
        rows: v.rows.map((r) => [r.code, r.name, w.level(r.level), r.warehouse, r.min, r.qty, r.shortage]), totals: [] };
    case "expiry":
      return { columns: ["code", "item", "batch", "warehouse", "qty", "expiry", "status", "daysLeft"].map((key) => ({ key })),
        rows: v.rows.map((r) => [r.code, r.name, r.batch, r.warehouse, r.qty, day(r.expiry), w.status(r.status), String(r.daysLeft)]), totals: [] };
    case "negative-stock":
      return { columns: ["code", "item", "warehouse", "batch", "qty", "warehouseQty", "reserved", "available"].map((key) => ({ key })),
        rows: v.rows.map((r) => [r.code, r.name, r.warehouse, r.batch, r.qty, r.warehouseQty, r.reserved, r.available]), totals: [] };
    case "in-transit":
      return { columns: ["number", "from", "to", "sentAt", "daysInTransit", "code", "item", "batch", "qty"].map((key) => ({ key })),
        rows: v.rows.flatMap((r) => r.lines.map((l) => [r.number, r.from, r.to, dayOf(r.sentAt), String(r.days), l.code, l.name, l.batch, l.qty])),
        totals: v.items.map((x) => [w.kind("allTransfers"), null, null, null, null, x.code, x.name, null, x.qty]) };
    case "slow-moving":
      return { columns: ["code", "item", "qty", "lastSale", "daysSince"].map((key) => ({ key })),
        rows: v.rows.map((r) => [r.code, r.name, r.qty, r.lastSale ? day(r.lastSale) : w.neverSold, r.daysSince === null ? null : String(r.daysSince)]), totals: [] };
    case "count-differences": {
      const cost = v.costVisible;
      return { columns: [...["postedAt", "number", "warehouse", "code", "item", "batch", "book", "movesAfter", "counted", "diff", "status"].map((key) => ({ key })),
        ...(cost ? [{ key: "value", cost: true }] : [])],   // the page's value column (minor 5)
        rows: v.rows.map((r) => [dayOf(r.postedAt), r.number, r.warehouse, r.code, r.name, r.batch, r.book, r.movesAfter, r.counted, r.diff, w.status(r.status),
          ...(cost ? [r.cost?.value ?? null] : [])]),
        // the totals say what they count in their first cell; the difference column stays empty (it is a quantity, minor 6)
        totals: [[`${w.kind("gains")} — ${w.count("gains", v.totals.gains)}`, ...Array<null>(10).fill(null), ...(cost ? [v.totals.gainValue ?? null] : [])],
          [`${w.kind("losses")} — ${w.count("losses", v.totals.losses)}`, ...Array<null>(10).fill(null), ...(cost ? [v.totals.lossValue ?? null] : [])],
          ...(cost ? [[w.kind("net"), ...Array<null>(10).fill(null), v.totals.netValue ?? null]] : [])] };
    }
    case "write-offs": {
      const cost = v.costVisible;
      return { columns: [...["date", "number", "kind", "reason", "code", "item", "warehouse", "batch", "qty", "pairNumber"].map((key) => ({ key })), ...(cost ? [{ key: "value", cost: true }] : [])],
        rows: v.rows.map((r) => [day(r.date), r.number, w.kind(r.kind), w.reason(r.reason), r.code, r.name, r.warehouse, r.batch, r.qty, r.pairNumber, ...(cost ? [r.value ?? null] : [])]),
        // a reason's totals: «حسب السبب» first, the counts in words in the kind column, the quantity column empty (minor 6)
        totals: v.totals.byReason.map((b) => [w.kind("byReason"), null, `${w.count("writtenOff", b.writtenOff)} / ${w.count("reversed", b.reversed)}`, w.reason(b.reason),
          null, null, null, null, null, null, ...(cost ? [b.value ?? null] : [])]) };
    }
  }
}

// ------------------------------------------------------------------------------------------------ CSV
/**
 * RFC 4180 CSV with a UTF-8 BOM so Excel opens Arabic text. The one builder is src/lib/export/csv.ts (T007 Task 13): a text cell starting
 * with = + - @ tab or CR is prefixed with ' (never read as a formula), except a plain number (-12.5 stays a number); null is an empty cell.
 */
export const toCsv = (header: string[], rows: (string | null)[][]): string => csvText(header, rows);

/** An ASCII file name: inventory-<report>-<yyyy-mm-dd>.csv */
export const csvFileName = (kind: InventoryReport, dayIso: string) => csvFileNameOf(`inventory-${kind}`, dayIso);
