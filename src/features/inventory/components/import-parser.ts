// Item import, client side (T003 Task 9a, TRD 05 §8): file bytes -> table -> rows in the RPC's shape. Browser-safe, no zod, no
// server code. The server is the authority on every VALUE: this module only maps columns and turns cells into text. Digits,
// decimal commas and booleans are passed through exactly as typed (Arabic-Indic digits are accepted by the RPC, a decimal comma
// is refused there with number_format and shown per row).
import { HEADERS, IMPORT_KEYS, REQUIRED_KEYS, TEMPLATE_ROWS, keyOfHeader } from "./import-columns";
import type { ImportKey, ImportRow } from "./import-columns";

export type { ImportRow } from "./import-columns";

/** The RPC takes at most 2000 rows per import (TRD 03 §5.7); larger files are refused before anything is sent. */
export const IMPORT_MAX_ROWS = 2000;

export type TableProblem =
  | { code: "empty_file" }
  | { code: "missing_column"; column: ImportKey }
  | { code: "unknown_column"; column: string }
  | { code: "duplicate_column"; column: ImportKey }
  | { code: "too_many_rows"; max: number };

export type ParsedTable = {
  rows: ImportRow[];
  /** The line (1-based, in the file) of each row, so a server row number can be shown as the line the person sees. */
  lines: number[];
  problems: TableProblem[];
};

function cellText(v: unknown): string {
  if (v === null || v === undefined) return "";
  if (typeof v === "string") return v.trim();
  if (typeof v === "number") return Number.isFinite(v) ? String(v) : "";
  if (typeof v === "boolean") return v ? "true" : "false";
  if (v instanceof Date) return Number.isNaN(v.getTime()) ? "" : v.toISOString().slice(0, 10);
  return String(v).trim();
}

/** A table of cells (first non-empty row = header) as import rows. Empty rows are skipped; the line of each kept row is recorded. */
export function tableToRows(table: unknown[][]): ParsedTable {
  const headerAt = table.findIndex((r) => r.some((c) => cellText(c) !== ""));
  if (headerAt < 0) return { rows: [], lines: [], problems: [{ code: "empty_file" }] };

  const problems: TableProblem[] = [];
  const columns: (ImportKey | null)[] = [];
  const seen = new Set<ImportKey>();
  for (const raw of table[headerAt]) {
    const text = cellText(raw);
    if (text === "") { columns.push(null); continue; }
    const key = keyOfHeader(text);
    if (!key) { problems.push({ code: "unknown_column", column: text }); columns.push(null); continue; }
    if (seen.has(key)) { problems.push({ code: "duplicate_column", column: key }); columns.push(null); continue; }
    seen.add(key);
    columns.push(key);
  }
  for (const key of REQUIRED_KEYS) if (!seen.has(key)) problems.push({ code: "missing_column", column: key });

  const rows: ImportRow[] = [];
  const lines: number[] = [];
  for (let i = headerAt + 1; i < table.length; i++) {
    const row: ImportRow = {};
    let any = false;
    table[i].forEach((raw, c) => {
      const key = columns[c];
      const text = cellText(raw);
      if (text !== "") any = true;
      if (key && text !== "") row[key] = text;
    });
    if (!any) continue;
    rows.push(row);
    lines.push(i + 1);
  }
  if (rows.length > IMPORT_MAX_ROWS) problems.push({ code: "too_many_rows", max: IMPORT_MAX_ROWS });
  return { rows, lines, problems };
}

/** The line in the file of the server's row number (1-based over the rows that were sent); an unknown row is shown as it is. */
export function fileLineOfRow(lines: number[], row: number): number {
  return lines[row - 1] ?? row;
}

/** CSV text as a table. Handles quotes, escaped quotes, newlines inside quotes, CRLF and a BOM; the delimiter (, ; or tab) is read from the header line. */
export function parseCsv(input: string): string[][] {
  const text = input.replace(/^﻿/, "");
  const firstLine = (() => {
    let inQ = false, end = text.length;
    for (let i = 0; i < text.length; i++) {
      const ch = text[i];
      if (ch === '"') inQ = !inQ;
      else if (!inQ && (ch === "\n" || ch === "\r")) { end = i; break; }
    }
    return text.slice(0, end);
  })();
  const count = (d: string) => firstLine.split(d).length - 1;
  const delimiter = [",", ";", "\t"].reduce((best, d) => (count(d) > count(best) ? d : best), ",");

  const out: string[][] = [];
  let row: string[] = [];
  let cell = "";
  let inQ = false;
  const endCell = () => { row.push(cell); cell = ""; };
  const endRow = () => { endCell(); out.push(row); row = []; };
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (inQ) {
      if (ch === '"') {
        if (text[i + 1] === '"') { cell += '"'; i++; } else inQ = false;
      } else cell += ch;
    } else if (ch === '"') inQ = true;
    else if (ch === delimiter) endCell();
    else if (ch === "\n") endRow();
    else if (ch === "\r") { if (text[i + 1] === "\n") i++; endRow(); }
    else cell += ch;
  }
  if (cell !== "" || row.length > 0) endRow();
  return out;
}

/** Bytes of a CSV file as text: UTF-8, or windows-1256 when the bytes are not valid UTF-8 (Arabic Excel's plain «CSV»). */
export function decodeCsv(bytes: ArrayBuffer | Uint8Array): string {
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    return new TextDecoder("windows-1256").decode(bytes);
  }
}

const quoteCell = (s: string) => (/[",\n\r;]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s);

/** The downloadable template: the headers and three sample rows, UTF-8 with a BOM so Excel opens Arabic correctly. */
export function buildTemplateCsv(locale: "ar" | "en"): string {
  const i = locale === "ar" ? 0 : 1;
  const lines = [IMPORT_KEYS.map((k) => HEADERS[k][i]), ...TEMPLATE_ROWS[locale]];
  return "﻿" + lines.map((l) => l.map(quoteCell).join(",")).join("\r\n") + "\r\n";
}

/** A file picked by the person as a table: `.xlsx` through the spreadsheet reader (loaded only now), anything else as CSV text. */
export async function readImportFile(file: { name: string; arrayBuffer(): Promise<ArrayBuffer> }): Promise<unknown[][]> {
  const bytes = await file.arrayBuffer();
  if (/\.xlsx$/i.test(file.name)) {
    const { readSheet } = await import("read-excel-file/universal");
    return (await readSheet(bytes)) as unknown[][];
  }
  return parseCsv(decodeCsv(bytes));
}
