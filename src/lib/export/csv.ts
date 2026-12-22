// The one CSV builder of the app (T007 Task 13): Excel-friendly CSV, made on the server, no .xlsx library.
// UTF-8 with a BOM (Excel opens Arabic), CRLF lines, RFC 4180 quoting, cells that can never run as a formula, numbers Excel can add up.
// Pure and tiny on purpose: the purchases and HR report buttons (client) import it too, so it imports nothing.

/**
 * A cell. A number is written as a plain number (no thousands separator, a dot, no currency, no Arabic-Indic digits); null is empty; a string
 * is text. `{ text }` is text made of digits that must keep its leading zeros in Excel (a phone, an item code, a tax number): written ="…".
 */
export type CsvCell = string | number | null | { text: string };

const BOM = "\uFEFF";
/** A text that is itself a plain number (the report tables carry their figures as strings): kept as it is, a negative one included. */
const PLAIN_NUMBER = /^-?\d+(\.\d+)?$/;
/** A text Excel would run as a formula (also after leading spaces, which it ignores), or a tab or carriage return that starts one. */
const FORMULA_START = /^[\t\r]|^[\s\u00a0\ufeff]*[=+\-@]/;
/** What a {text} cell may hold to be written ="…": digits, spaces, + and -. Nothing else, so no value can break out of the quotes. */
const TEXT_DIGITS = /^[0-9 +-]+$/;

function numberCell(n: number): string {
  if (!Number.isFinite(n)) return "";
  const s = String(n);
  // 1e21 and 1e-7 print with an exponent: a plain decimal is what a merchant adds up
  return /e/i.test(s) ? n.toLocaleString("en-US", { useGrouping: false, maximumFractionDigits: 20 }) : s;
}

function quoted(s: string): string {
  return /[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

function textCell(s: string): string {
  if (PLAIN_NUMBER.test(s)) return s;
  return quoted(FORMULA_START.test(s) ? `'${s}` : s);
}

function cell(v: CsvCell): string {
  if (v === null || v === undefined) return "";
  if (typeof v === "number") return numberCell(v);
  if (typeof v === "string") return textCell(v);
  if (v.text === "") return "";
  // ="0912345678": Excel reads it as the text, zeros kept. The quotes are ours (the digits hold none), so the field needs no more quoting.
  if (TEXT_DIGITS.test(v.text)) return `="${v.text}"`;
  return quoted(FORMULA_START.test(v.text) ? `'${v.text}` : v.text);
}

/** The whole file: BOM, the header, the rows, each line ended by CRLF. */
export function csvText(header: string[], rows: CsvCell[][]): string {
  return BOM + [header, ...rows].map((r) => r.map(cell).join(",")).join("\r\n") + "\r\n";
}

/** ASCII only: <base>-<yyyy-mm-dd>.csv (an Arabic name never reaches a header). */
export function csvFileName(base: string, dayIso: string): string {
  const b = base.replace(/[^A-Za-z0-9_-]+/g, "-").replace(/^-+|-+$/g, "") || "export";
  return `${b}-${dayIso.replace(/[^0-9-]/g, "")}.csv`;
}

/** The download: private and never cached (it holds the company's figures), an attachment, UTF-8. */
export function csvResponse(text: string, fileName: string): Response {
  const safe = fileName.replace(/[^\x20-\x7e]|["\\]/g, "");
  return new Response(text, {
    headers: {
      "Cache-Control": "private, no-store",
      "Content-Type": "text/csv; charset=utf-8",
      "Content-Disposition": `attachment; filename="${safe}"`,
      "X-Content-Type-Options": "nosniff",
    },
  });
}
