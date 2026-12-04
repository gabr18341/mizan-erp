// Opening stock from a file (ruling R45), client side: file bytes -> table (the catalog import's reader) -> the rows the grid holds.
// Values pass through as typed: the server judges every one (opening_stock_validate). Browser-safe, no zod.
import { displayToIso } from "@/lib/date/dates";
import { normalizeHeader } from "../import-columns";
import type { OpeningDraft } from "./stock-model";
import { OPENING_ROWS_CAP } from "./stock-model";

export const OPENING_KEYS = ["warehouse_code", "item_code", "unit", "qty", "unit_cost", "batch_no", "expiry_date"] as const;
export type OpeningKey = (typeof OPENING_KEYS)[number];
const REQUIRED: OpeningKey[] = ["warehouse_code", "item_code", "unit", "qty", "unit_cost"];

/** [Arabic, English] headers of the template; either (and the key itself) is read. */
export const OPENING_HEADERS: Record<OpeningKey, [string, string]> = {
  warehouse_code: ["رمز المخزن", "warehouse code"], item_code: ["رمز الصنف", "item code"], unit: ["الوحدة", "unit"], qty: ["الكمية", "quantity"],
  unit_cost: ["تكلفة الوحدة", "unit cost"], batch_no: ["رقم التشغيلة", "batch number"], expiry_date: ["تاريخ الانتهاء", "expiry date"],
};
const ALIAS = new Map<string, OpeningKey>();
for (const k of OPENING_KEYS) for (const n of [k, ...OPENING_HEADERS[k]]) ALIAS.set(normalizeHeader(n), k);

export type OpeningTableProblem =
  | { code: "empty_file" } | { code: "missing_column"; column: OpeningKey } | { code: "unknown_column"; column: string }
  | { code: "duplicate_column"; column: OpeningKey } | { code: "too_many_rows"; max: number };

function cell(v: unknown): string {
  if (v === null || v === undefined) return "";
  if (v instanceof Date) return Number.isNaN(v.getTime()) ? "" : v.toISOString().slice(0, 10);
  if (typeof v === "number") return Number.isFinite(v) ? String(v) : "";
  return String(v).trim();
}
/** An expiry cell: ISO kept, day/month/year turned into ISO, anything else kept as typed (the server names the problem). */
const expiry = (text: string) => (/^\d{4}-\d{2}-\d{2}$/.test(text) || text === "" ? text : displayToIso(text) ?? text);

let seq = 0;
/** A table of cells (first non-empty row = header) as opening rows, with the file line of each; problems name what is wrong. */
export function openingTableToRows(table: unknown[][]): { rows: OpeningDraft[]; lines: number[]; problems: OpeningTableProblem[] } {
  const headerAt = table.findIndex((r) => r.some((c) => cell(c) !== ""));
  if (headerAt < 0) return { rows: [], lines: [], problems: [{ code: "empty_file" }] };
  const problems: OpeningTableProblem[] = [];
  const cols: (OpeningKey | null)[] = [];
  const seen = new Set<OpeningKey>();
  for (const raw of table[headerAt]) {
    const text = cell(raw);
    if (!text) { cols.push(null); continue; }
    const key = ALIAS.get(normalizeHeader(text)) ?? null;
    if (!key) { problems.push({ code: "unknown_column", column: text }); cols.push(null); continue; }
    if (seen.has(key)) { problems.push({ code: "duplicate_column", column: key }); cols.push(null); continue; }
    seen.add(key); cols.push(key);
  }
  for (const k of REQUIRED) if (!seen.has(k)) problems.push({ code: "missing_column", column: k });
  const rows: OpeningDraft[] = [];
  const lines: number[] = [];
  for (let i = headerAt + 1; i < table.length; i++) {
    const v: Partial<Record<OpeningKey, string>> = {};
    let any = false;
    (table[i] ?? []).forEach((raw, c) => { const k = cols[c]; const t = cell(raw); if (t) any = true; if (k && t) v[k] = t; });
    if (!any) continue;
    rows.push({ key: `f${seq++}`, warehouseCode: v.warehouse_code ?? "", itemCode: v.item_code ?? "", unit: v.unit ?? "", qty: v.qty ?? "", unitCost: v.unit_cost ?? "",
      batchNo: v.batch_no ?? "", expiryDate: expiry(v.expiry_date ?? "") });
    lines.push(i + 1);
  }
  if (rows.length > OPENING_ROWS_CAP) problems.push({ code: "too_many_rows", max: OPENING_ROWS_CAP });
  return { rows, lines, problems };
}

const quote = (s: string) => (/[",\n\r;]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s);
/** The downloadable template: headers and two sample rows, UTF-8 with a BOM so Excel opens Arabic correctly. */
export function buildOpeningTemplateCsv(locale: "ar" | "en"): string {
  const i = locale === "ar" ? 0 : 1;
  const sample = [["MAIN", "SUG1", locale === "ar" ? "كرتونة" : "Carton", "10", "26500", "", ""], ["MAIN", "MLK1", locale === "ar" ? "حبة" : "Piece", "60", "1850", "LB-2611", "2027-03-31"]];
  return "﻿" + [OPENING_KEYS.map((k) => OPENING_HEADERS[k][i]), ...sample].map((l) => l.map(quote).join(",")).join("\r\n") + "\r\n";
}
