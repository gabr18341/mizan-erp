// The suppliers and customers import, browser side (T005 Task 11; carry 2): a file's table -> the rows import_suppliers_* /
// import_customers_* take (20270120000002 F, 20270120000001 C). Pure: column mapping and cell text only; the server judges every value.

export type PartyKind = "suppliers" | "customers";

/** The columns of each kind: key, Arabic header, English header. The first is required. */
export const PARTY_COLUMNS: Record<PartyKind, readonly (readonly [key: string, ar: string, en: string])[]> = {
  suppliers: [
    ["name", "الاسم", "Name"], ["phone", "الهاتف", "Phone"], ["address", "العنوان", "Address"], ["currency", "العملة", "Currency"],
    ["payment_terms_days", "مدة السداد بالأيام", "Payment terms (days)"], ["notes", "ملاحظات", "Notes"],
    ["opening_balance", "الرصيد الافتتاحي", "Opening balance"], ["branch", "فرع الرصيد", "Branch of the balance"],
    // M6 (20270121000006): optional; a file without them imports exactly as before
    ["tax_number", "الرقم الضريبي", "Tax number"], ["commercial_registration", "السجل التجاري", "Commercial registration"],
    ["contact_name", "اسم المسؤول", "Contact person"], ["email", "البريد الإلكتروني", "Email"], ["bank_name", "اسم البنك", "Bank"],
    ["bank_account_no", "رقم الحساب", "Account number"], ["iban", "الآيبان", "IBAN"],
  ],
  customers: [
    ["name", "الاسم", "Name"], ["phone", "الهاتف", "Phone"], ["currency", "العملة", "Currency"], ["credit_limit", "حد الائتمان", "Credit limit"],
    ["payment_terms_days", "مدة السداد بالأيام", "Payment terms (days)"], ["branches", "الفروع", "Branches"], ["opening_balance", "الرصيد الافتتاحي", "Opening balance"],
    // M5 (migration 20270121000005 F): optional; a file without them imports as before (the type is then the company's default)
    ["customer_type", "نوع العميل", "Customer type"], ["tax_number", "الرقم الضريبي", "Tax number"],
    ["commercial_registration", "السجل التجاري", "Commercial registration"], ["national_id", "الرقم الوطني", "National ID"],
    ["contact_name", "مسؤول التواصل", "Contact person"], ["email", "البريد الإلكتروني", "Email"],
  ],
};

/** The rows one file may carry (the RPCs' limit), and those of them that may carry an opening balance (each posts an entry). */
export const PARTY_MAX_ROWS = { suppliers: 1000, customers: 1000 } as const;
export const PARTY_MAX_OPENINGS = 500;

export type PartyRow = Record<string, string>;
export type PartyProblem = { code: "empty_file" } | { code: "missing_column"; column: string } | { code: "unknown_column"; column: string }
  | { code: "duplicate_column"; column: string } | { code: "too_many_rows"; max: number };

const norm = (s: string) => s.trim().toLowerCase().replace(/\s+/g, " ").replace(/[ـ]/g, "");

function cellText(v: unknown): string {
  if (v === null || v === undefined) return "";
  if (typeof v === "string") return v.trim();
  if (typeof v === "number") return Number.isFinite(v) ? String(v) : "";
  if (v instanceof Date) return Number.isNaN(v.getTime()) ? "" : v.toISOString().slice(0, 10);
  return String(v).trim();
}

/** The key of a header cell (Arabic, English or the key itself, case and spaces ignored), or null. */
export function keyOfPartyHeader(kind: PartyKind, header: string): string | null {
  const h = norm(header);
  return PARTY_COLUMNS[kind].find(([k, ar, en]) => norm(k) === h || norm(ar) === h || norm(en) === h)?.[0] ?? null;
}

/** A table (first non-empty row = the header) as import rows; empty rows skipped; each kept row's line in the file recorded. */
export function partyRows(kind: PartyKind, table: unknown[][]): { rows: PartyRow[]; lines: number[]; problems: PartyProblem[] } {
  const at = table.findIndex((r) => r.some((c) => cellText(c) !== ""));
  if (at < 0) return { rows: [], lines: [], problems: [{ code: "empty_file" }] };
  const problems: PartyProblem[] = [];
  const cols: (string | null)[] = [];
  const seen = new Set<string>();
  for (const raw of table[at]) {
    const text = cellText(raw);
    if (text === "") { cols.push(null); continue; }
    const key = keyOfPartyHeader(kind, text);
    if (!key) { problems.push({ code: "unknown_column", column: text }); cols.push(null); continue; }
    if (seen.has(key)) { problems.push({ code: "duplicate_column", column: key }); cols.push(null); continue; }
    seen.add(key);
    cols.push(key);
  }
  if (!seen.has("name")) problems.push({ code: "missing_column", column: "name" });
  const rows: PartyRow[] = [];
  const lines: number[] = [];
  for (let i = at + 1; i < table.length; i++) {
    const row: PartyRow = {};
    let any = false;
    table[i].forEach((raw, c) => {
      const text = cellText(raw);
      if (text !== "") any = true;
      const key = cols[c];
      if (key && text !== "") row[key] = text;
    });
    if (!any) continue;
    rows.push(row);
    lines.push(i + 1);
  }
  if (rows.length > PARTY_MAX_ROWS[kind]) problems.push({ code: "too_many_rows", max: PARTY_MAX_ROWS[kind] });
  return { rows, lines, problems };
}

const quote = (s: string) => (/[",\n\r;]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s);

/** The template CSV (UTF-8 with a BOM so Excel opens Arabic): the headers and two sample rows. */
export function partyTemplate(kind: PartyKind, lang: "ar" | "en"): string {
  const cols = PARTY_COLUMNS[kind];
  const head = cols.map(([, ar, en]) => (lang === "ar" ? ar : en));
  const sample: Record<PartyKind, string[][]> = {
    suppliers: [
      ["شركة النيل للتوريدات", "0912345678", "الخرطوم بحري", "SDG", "30", "", "150000", "", "300123456", "", "عثمان علي", "", "بنك الخرطوم", "1234567", ""],
      ["Gulf Trading", "+971501234567", "", "USD", "", "", "", "", "", "", "", "", "", "", "AE070331234567890123456"],
    ],
    customers: [["محمد أحمد", "0912345678", "SDG", "500000", "30", "", "20000", "فرد", "", "", "", "", ""],
      ["بقالة السلام", "0923456789", "SDG", "", "", "", "", "شركة", "300123456", "12345", "", "عثمان علي", ""]],
  };
  return "\uFEFF" + [head, ...sample[kind]].map((r) => r.map(quote).join(",")).join("\r\n") + "\r\n";
}

export type PartyRowError = { row: number; field: string; code: string; max?: number };

/**
 * The row errors an APPLY refused with (M-6): a VALIDATION_FAILED of rows found again at apply (the file changed meanwhile, another import
 * ran), or a row's own refusal raised with {row} (a duplicate code, a closed period of the opening…). [] = not a row's refusal.
 */
export function applyRowErrors(result: { ok: boolean; code?: string; detail?: unknown }): PartyRowError[] {
  if (result.ok) return [];
  const d = (result.detail ?? {}) as { row?: unknown; field?: unknown; errors?: unknown };
  const errs = Array.isArray(d.errors) ? (d.errors as Record<string, unknown>[]) : [];
  const rows = errs.filter((e) => typeof e.row === "number" && typeof e.field === "string" && typeof e.code === "string")
    .map((e) => ({ row: e.row as number, field: e.field as string, code: e.code as string, ...(typeof e.max === "number" ? { max: e.max } : {}) }));
  if (rows.length) return rows;
  if (typeof d.row !== "number") return [];
  const first = errs.find((e) => typeof e.field === "string" && typeof e.code === "string");
  return [{ row: d.row, field: first ? String(first.field) : typeof d.field === "string" ? d.field : "name", code: first ? String(first.code) : String(result.code ?? "invalid").toLowerCase() }];
}

/** M5: a duplicate warning of import_customers_validate / _apply: a number a customer the importer can see holds, or an earlier row holds. */
export type PartyWarning = { row: number; field: "tax_number" | "commercial_registration" } & ({ code: string; name: string; others?: number } | { otherRow: number });

/** The duplicate_identity warnings of a customers import answer, in row order; anything else is ignored (the file stays valid with them). */
export function partyWarnings(warnings: unknown): PartyWarning[] {
  if (!Array.isArray(warnings)) return [];
  const out: PartyWarning[] = [];
  for (const w of warnings as Record<string, unknown>[]) {
    if (w?.code !== "duplicate_identity" || typeof w.row !== "number" || (w.field !== "tax_number" && w.field !== "commercial_registration")) continue;
    if (typeof w.other_row === "number") out.push({ row: w.row, field: w.field, otherRow: w.other_row });
    else if (typeof w.customer_code === "string" && typeof w.customer_name === "string") {
      // count: how many customers the importer can see hold it (the first is named); `others` only when there are more
      const others = typeof w.count === "number" && Number.isInteger(w.count) && w.count > 1 ? w.count - 1 : 0;
      out.push({ row: w.row, field: w.field, code: w.customer_code, name: w.customer_name, ...(others > 0 ? { others } : {}) });
    }
  }
  return out.sort((a, b) => a.row - b.row);
}

/** A duplicate-number warning of the suppliers import (M6): held by an existing supplier (named) or by an earlier row of the file. */
export type PartyRowWarning = { row: number; field: "tax_number" | "commercial_registration" } & ({ supplierName: string; supplierCode: string } | { firstRow: number });

/** The import's warnings ({code, row, field, supplier_code, supplier_name} | {code, row, field, first_row}), by row; others are ignored. */
export function partyRowWarnings(warnings: unknown): Map<number, PartyRowWarning[]> {
  const out = new Map<number, PartyRowWarning[]>();
  for (const w of Array.isArray(warnings) ? (warnings as Record<string, unknown>[]) : []) {
    if (!w || (w.code !== "TAX_NUMBER_IN_USE" && w.code !== "COMMERCIAL_REGISTRATION_IN_USE") || typeof w.row !== "number") continue;
    const field = w.code === "TAX_NUMBER_IN_USE" ? "tax_number" : "commercial_registration";
    const one: PartyRowWarning | null = typeof w.first_row === "number" ? { row: w.row, field, firstRow: w.first_row }
      : typeof w.supplier_name === "string" ? { row: w.row, field, supplierName: w.supplier_name, supplierCode: typeof w.supplier_code === "string" ? w.supplier_code : "" }
      : null;
    if (one) out.set(w.row, [...(out.get(w.row) ?? []), one]);
  }
  return out;
}

/**
 * Wave-2 merge of M5 and M6: one shape for the screen. The customers RPCs answer `duplicate_identity` (M5, read by partyWarnings) and
 * the suppliers RPCs `TAX_NUMBER_IN_USE` / `COMMERCIAL_REGISTRATION_IN_USE` (M6, read by partyRowWarnings); each kind is read only
 * with its own reader, and both become {row, field} with the holder (a party the importer can see) or the earlier row of the file.
 */
export type PartyImportWarning = { row: number; field: "tax_number" | "commercial_registration" }
  & ({ holder: { name: string; code: string; others?: number } } | { earlierRow: number });

/** The duplicate-number warnings of an import answer of `kind`, by row (1 = the first data row), in row order; others are ignored. */
export function partyImportWarnings(kind: PartyKind, warnings: unknown): Map<number, PartyImportWarning[]> {
  const out = new Map<number, PartyImportWarning[]>();
  const add = (w: PartyImportWarning) => out.set(w.row, [...(out.get(w.row) ?? []), w]);
  if (kind === "customers") {
    for (const w of partyWarnings(warnings)) {
      add("otherRow" in w ? { row: w.row, field: w.field, earlierRow: w.otherRow }
        : { row: w.row, field: w.field, holder: { name: w.name, code: w.code, ...(w.others ? { others: w.others } : {}) } });
    }
  } else {
    for (const w of [...partyRowWarnings(warnings).values()].flat().sort((a, b) => a.row - b.row)) {
      add("firstRow" in w ? { row: w.row, field: w.field, earlierRow: w.firstRow } : { row: w.row, field: w.field, holder: { name: w.supplierName, code: w.supplierCode } });
    }
  }
  return out;
}

/** How many rows show their duplicate warnings: a row with an error shows its errors only, so its warnings are not counted. */
export function shownWarningRows(warnings: ReadonlyMap<number, readonly PartyImportWarning[]>, errorRows: ReadonlySet<number>): number {
  let n = 0;
  for (const row of warnings.keys()) if (!errorRows.has(row)) n += 1;
  return n;
}
