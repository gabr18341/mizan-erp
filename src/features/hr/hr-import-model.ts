// The HR imports, browser side (T005 Task 12, carry 8): a file's table -> the rows import_employees_* (20270120000007 L) and attendance_import
// (20270120000007 F) take. Pure: column mapping and cell text only; the server judges every value.

export type HrImportKind = "employees" | "attendance";

/** The columns of each kind: key, Arabic header, English header. The required ones are listed in REQUIRED. */
export const HR_COLUMNS: Record<HrImportKind, readonly (readonly [key: string, ar: string, en: string])[]> = {
  employees: [
    ["full_name", "الاسم", "Name"], ["code", "الرقم", "Code"], ["phone", "الهاتف", "Phone"], ["branch", "الفرع", "Branch"],
    ["department", "القسم", "Department"], ["job_title", "الوظيفة", "Job title"], ["hired_on", "تاريخ التعيين", "Hired on"],
    ["pay_method", "طريقة الصرف", "Pay method"], ["bank_account", "الحساب البنكي", "Bank account"], ["basic_salary", "الراتب الأساسي", "Basic salary"],
    ["salary_currency", "عملة الراتب", "Salary currency"],
    // the identity (M4, 20270121000004): optional; the import already needs hr.employees.manage, the right that reads it
    ["id_type", "نوع الوثيقة", "Document type"], ["id_number", "رقم الوثيقة", "Document number"], ["id_expiry", "انتهاء الوثيقة", "Document expiry"],
    ["nationality", "الجنسية", "Nationality"], ["date_of_birth", "تاريخ الميلاد", "Date of birth"], ["gender", "الجنس", "Gender"],
    ["social_insurance_no", "رقم التأمين الاجتماعي", "Social insurance number"],
    // his contact data (T009): optional
    ["email", "البريد الإلكتروني", "Email"], ["address", "العنوان", "Address"], ["emergency_name", "جهة الطوارئ", "Emergency contact"],
    ["emergency_relation", "صلة القرابة", "Emergency relation"], ["emergency_phone", "هاتف الطوارئ", "Emergency phone"],
  ],
  attendance: [
    ["employee_code", "رقم الموظف", "Employee code"], ["day", "اليوم", "Day"], ["status", "الحالة", "Status"], ["leave_type_code", "نوع الإجازة", "Leave type"],
    ["late_minutes", "دقائق التأخير", "Late minutes"], ["overtime_hours", "ساعات إضافية", "Overtime hours"], ["note", "ملاحظة", "Note"],
  ],
};
export const HR_REQUIRED: Record<HrImportKind, string[]> = { employees: ["full_name", "hired_on"], attendance: ["employee_code", "day", "status"] };
/** The rows one file may carry (the RPCs' limits: 1000 employees, 3000 attendance rows). */
export const HR_MAX_ROWS: Record<HrImportKind, number> = { employees: 1000, attendance: 3000 };

export type HrRow = Record<string, string>;
export type HrProblem = { code: "empty_file" } | { code: "missing_column"; column: string } | { code: "unknown_column"; column: string }
  | { code: "duplicate_column"; column: string } | { code: "too_many_rows"; max: number };

const norm = (s: string) => s.trim().toLowerCase().replace(/\s+/g, " ").replace(/[ـ]/g, "");
const DIGITS = "٠١٢٣٤٥٦٧٨٩";

function cellText(v: unknown): string {
  if (v === null || v === undefined) return "";
  if (typeof v === "string") return v.trim();
  if (typeof v === "number") return Number.isFinite(v) ? String(v) : "";
  if (v instanceof Date) return Number.isNaN(v.getTime()) ? "" : v.toISOString().slice(0, 10);
  return String(v).trim();
}

/** The Arabic words a device file or a person may use for a status, as the RPC's values (anything else goes as typed: the server refuses it). */
const STATUS: Record<string, string> = { "غائب": "absent", "غياب": "absent", "إجازة": "leave", "اجازة": "leave", "حاضر": "present", "حضور": "present" };

/**
 * A day as YYYY-MM-DD when it is clearly one (YYYY-MM-DD, D/M/YYYY, Arabic digits); else as typed (the server says day/invalid on its row).
 */
export function dayText(s: string): string {
  const t = s.trim().replace(/[٠-٩]/g, (c) => String(DIGITS.indexOf(c)));
  if (/^\d{4}-\d{2}-\d{2}$/.test(t)) return t;
  const m = t.match(/^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$/);
  return m ? `${m[3]}-${m[2].padStart(2, "0")}-${m[1].padStart(2, "0")}` : s.trim();
}

/** The key of a header cell (Arabic, English or the key itself, case and spaces ignored), or null. */
export function keyOfHrHeader(kind: HrImportKind, header: string): string | null {
  const h = norm(header);
  return HR_COLUMNS[kind].find(([k, ar, en]) => norm(k) === h || norm(ar) === h || norm(en) === h)?.[0] ?? null;
}

/** A table (first non-empty row = the header) as import rows; empty rows skipped; each kept row's line in the file recorded. */
export function hrRows(kind: HrImportKind, table: unknown[][]): { rows: HrRow[]; lines: number[]; problems: HrProblem[] } {
  const at = table.findIndex((r) => r.some((c) => cellText(c) !== ""));
  if (at < 0) return { rows: [], lines: [], problems: [{ code: "empty_file" }] };
  const problems: HrProblem[] = [];
  const cols: (string | null)[] = [];
  const seen = new Set<string>();
  for (const raw of table[at]) {
    const text = cellText(raw);
    if (text === "") { cols.push(null); continue; }
    const key = keyOfHrHeader(kind, text);
    if (!key) { problems.push({ code: "unknown_column", column: text }); cols.push(null); continue; }
    if (seen.has(key)) { problems.push({ code: "duplicate_column", column: key }); cols.push(null); continue; }
    seen.add(key);
    cols.push(key);
  }
  for (const k of HR_REQUIRED[kind]) if (!seen.has(k)) problems.push({ code: "missing_column", column: k });
  const rows: HrRow[] = [];
  const lines: number[] = [];
  for (let i = at + 1; i < table.length; i++) {
    const row: HrRow = {};
    let any = false;
    table[i].forEach((raw, c) => {
      const text = cellText(raw);
      if (text !== "") any = true;
      const key = cols[c];
      if (!key || text === "") return;
      if (kind === "attendance" && key === "day") row[key] = dayText(text);
      else if (kind === "attendance" && key === "status") row[key] = STATUS[text] ?? text.toLowerCase();
      else if (kind === "attendance" && (key === "late_minutes" || key === "overtime_hours")) row[key] = text.replace(/[٠-٩]/g, (d) => String(DIGITS.indexOf(d)));
      else row[key] = text;
    });
    if (!any) continue;
    rows.push(row);
    lines.push(i + 1);
  }
  if (rows.length > HR_MAX_ROWS[kind]) problems.push({ code: "too_many_rows", max: HR_MAX_ROWS[kind] });
  return { rows, lines, problems };
}

const quote = (s: string) => (/[",\n\r;]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s);

/** The template CSV (UTF-8 with a BOM so Excel opens Arabic): the headers and two sample rows. */
export function hrTemplate(kind: HrImportKind, lang: "ar" | "en"): string {
  const head = HR_COLUMNS[kind].map(([, ar, en]) => (lang === "ar" ? ar : en));
  const sample: Record<HrImportKind, string[][]> = {
    employees: [
      ["أحمد علي", "", "0912345678", "", "المبيعات", "بائع", "2026-01-01", "cash", "", "300000", "SDG", "الرقم الوطني", "11223344556", "", "سوداني", "1990-05-14", "ذكر", "", "ahmed@example.com", "أم درمان، الثورة", "علي حسن", "الأب", "0912000001"],
      ["سارة محمد", "", "0923456789", "", "", "محاسبة", "01/03/2026", "bank", "BNK-1234", "450000", "SDG", "جواز سفر", "P01234567", "31/12/2030", "سودانية", "15/08/1995", "أنثى", "SI-2041", "", "", "", "", ""],
    ],
    attendance: [["E00001", "2026-12-14", "absent", "", "", "", ""], ["E00002", "2026-12-14", "present", "", "20", "", "زحمة"]],
  };
  return "\uFEFF" + [head, ...sample[kind]].map((r) => r.map(quote).join(",")).join("\r\n") + "\r\n";
}

/** An expired document the employees import will store all the same (the server's warning {code:'ID_EXPIRED', row, id_expiry}, M4). */
export type ExpiredIdentity = { row: number; idExpiry: string };
/** The ID_EXPIRED warnings of import_employees_validate / _apply, in row order; anything else is ignored. */
export function expiredIdentities(warnings: unknown): ExpiredIdentity[] {
  if (!Array.isArray(warnings)) return [];
  const out: ExpiredIdentity[] = [];
  for (const w of warnings as unknown[]) {
    if (!w || typeof w !== "object") continue;
    const { code, row, id_expiry } = w as { code?: unknown; row?: unknown; id_expiry?: unknown };
    if (code === "ID_EXPIRED" && typeof row === "number" && Number.isInteger(row) && row > 0 && typeof id_expiry === "string") out.push({ row, idExpiry: id_expiry });
  }
  return out.sort((a, b) => a.row - b.row);
}
