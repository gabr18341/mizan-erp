// An employee's identity form (Mizan missing-fields plan, task M4; migration 20270121000004), pure and browser-safe: the values as the form
// holds them, the same normal form and rules the server applies (private.identity_code and private.employee_identity_errors), and the
// payload of employee_identity_set - only what changed (a key not sent stays on the server; null clears it). The server is the authority.
import { fail } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { EmployeeIdentity, Gender, IdentityType } from "@/types/hr";

export const ID_TYPES: readonly IdentityType[] = ["national_id", "passport", "residence"];
export const GENDERS: readonly Gender[] = ["male", "female"];

/** The form's values: text as typed, "" = none. Dates are ISO (DateInput). */
export type IdentityForm = {
  idType: IdentityType | ""; idNumber: string; idExpiry: string; nationality: string; dateOfBirth: string; gender: Gender | ""; socialInsuranceNo: string;
};
export const EMPTY_IDENTITY: IdentityForm = { idType: "", idNumber: "", idExpiry: "", nationality: "", dateOfBirth: "", gender: "", socialInsuranceNo: "" };

/** The stored identity as the form shows it (none = empty). */
export function identityForm(row: EmployeeIdentity | null): IdentityForm {
  if (!row) return EMPTY_IDENTITY;
  return {
    idType: row.idType ?? "", idNumber: row.idNumber ?? "", idExpiry: row.idExpiry ?? "", nationality: row.nationality ?? "", dateOfBirth: row.dateOfBirth ?? "",
    gender: row.gender ?? "", socialInsuranceNo: row.socialInsuranceNo ?? "",
  };
}

const ARABIC = "٠١٢٣٤٥٦٧٨٩";
const PERSIAN = "۰۱۲۳۴۵۶۷۸۹";
/** Unicode blanks and the marks private.trim_ws removes at the ends (bidi marks, zero-width characters, the BOM). */
const EDGE = /^[\s\u00ad\u061c\u180e\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]+|[\s\u00ad\u061c\u180e\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]+$/g;
const trimWs = (s: string) => s.replace(EDGE, "");

/** A document or insurance number as the server stores it: ASCII digits, upper case, single blanks, trimmed ends ("" when nothing). */
export function identityCode(text: string | null | undefined): string {
  const t = trimWs(text ?? "").replace(/[٠-٩۰-۹]/g, (d) => String(ARABIC.includes(d) ? ARABIC.indexOf(d) : PERSIAN.indexOf(d)));
  return t.toUpperCase().replace(/\s+/g, " ");
}

/** The form's values in the server's stored form ("" = none). */
export function normalised(f: IdentityForm): IdentityForm {
  return {
    idType: f.idType, idNumber: identityCode(f.idNumber), idExpiry: f.idExpiry.trim(), nationality: trimWs(f.nationality), dateOfBirth: f.dateOfBirth.trim(),
    gender: f.gender, socialInsuranceNo: identityCode(f.socialInsuranceNo),
  };
}

export type IdentityField = "id_type" | "id_number" | "id_expiry" | "nationality" | "date_of_birth" | "gender" | "social_insurance_no";
export type IdentityProblem = { field: IdentityField; code: "required" | "invalid" | "before_birth" | "future" | "after_hire" };

const CODE = /^[0-9A-Z]([0-9A-Z/ -]*[0-9A-Z])?$/;
const control = (ch: string) => { const c = ch.charCodeAt(0); return (c >= 1 && c <= 31) || c === 127; };
const DAY = /^\d{4}-\d{2}-\d{2}$/;

/**
 * The server's rules (private.employee_identity_errors) on the values as they would be stored, in its field order. `today` = the company's
 * day, `hiredOn` = the employee's hire date (ISO). An empty list = the server would accept them (but for a duplicate document, which only
 * the server knows).
 */
export function identityProblems(form: IdentityForm, ctx: { today: string; hiredOn: string }): IdentityProblem[] {
  const f = normalised(form);
  const out: IdentityProblem[] = [];
  if (f.idType && !ID_TYPES.includes(f.idType)) out.push({ field: "id_type", code: "invalid" });
  else if (!f.idType && f.idNumber) out.push({ field: "id_type", code: "required" });
  if (f.idNumber && !(f.idNumber.length >= 3 && f.idNumber.length <= 40 && CODE.test(f.idNumber))) out.push({ field: "id_number", code: "invalid" });
  else if (!f.idNumber && (f.idType || f.idExpiry)) out.push({ field: "id_number", code: "required" });
  const dobOk = DAY.test(f.dateOfBirth);
  if (f.idExpiry && (!DAY.test(f.idExpiry) || f.idExpiry < "1900-01-01" || f.idExpiry > "2199-12-31")) out.push({ field: "id_expiry", code: "invalid" });
  else if (f.idExpiry && dobOk && f.idExpiry <= f.dateOfBirth) out.push({ field: "id_expiry", code: "before_birth" });
  if (f.nationality && (f.nationality.length > 60 || [...f.nationality].some(control))) out.push({ field: "nationality", code: "invalid" });
  if (f.dateOfBirth) {
    if (!dobOk || f.dateOfBirth < "1900-01-01") out.push({ field: "date_of_birth", code: "invalid" });
    else if (f.dateOfBirth >= ctx.today) out.push({ field: "date_of_birth", code: "future" });
    else if (ctx.hiredOn && f.dateOfBirth >= ctx.hiredOn) out.push({ field: "date_of_birth", code: "after_hire" });
  }
  if (f.gender && !GENDERS.includes(f.gender)) out.push({ field: "gender", code: "invalid" });
  if (f.socialInsuranceNo && !(f.socialInsuranceNo.length <= 30 && CODE.test(f.socialInsuranceNo))) out.push({ field: "social_insurance_no", code: "invalid" });
  return out;
}

/** The camelCase keys of the action and the server's keys. */
export const IDENTITY_KEYS: readonly [keyof IdentityForm, IdentityField][] = [
  ["idType", "id_type"], ["idNumber", "id_number"], ["idExpiry", "id_expiry"], ["nationality", "nationality"], ["dateOfBirth", "date_of_birth"],
  ["gender", "gender"], ["socialInsuranceNo", "social_insurance_no"],
];

/** What employee_identity_set receives: only the values that differ from the stored ones, compared in the stored form; "" is sent as null. */
export type IdentityChanges = Partial<{ [K in keyof IdentityForm]: Exclude<IdentityForm[K], ""> | null }>;
export function identityChanges(stored: IdentityForm, form: IdentityForm): IdentityChanges {
  const a = normalised(stored);
  const b = normalised(form);
  const out: Record<string, string | null> = {};
  for (const [k] of IDENTITY_KEYS) if (a[k] !== b[k]) out[k] = b[k] === "" ? null : b[k];
  return out as IdentityChanges;
}

/** The document has expired (the server stores it with the id_expired warning; the card says so). */
export const identityExpired = (f: IdentityForm, today: string) => DAY.test(f.idExpiry) && f.idExpiry < today;

/**
 * The latest date of birth the rules accept: the day before `today` (the company's day; born today or later is `future`), as the date
 * field's max. undefined = no limit (a day that is not ISO).
 */
export function latestBirthDay(today: string): string | undefined {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(today);
  if (!m) return undefined;
  const d = new Date(Date.UTC(+m[1], +m[2] - 1, +m[3] - 1));
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}-${String(d.getUTCDate()).padStart(2, "0")}`;
}

/**
 * employee_identity_set's answer as an action result (20270121000004 H): a member who does not cover every branch gets a collision as the
 * unraised {ok:false, code:'DUPLICATE', field} (so the server's count of such answers is kept), shown exactly as the raised DUPLICATE
 * {field} of everybody else. Any other answer is passed through.
 */
export function identitySetResult<T>(res: ActionResult<T>): ActionResult<T> {
  if (!res.ok) return res;
  const d = res.data as { ok?: unknown; code?: unknown; field?: unknown } | null;
  if (d && typeof d === "object" && d.ok === false) {
    return fail(d.code === "DUPLICATE" ? "DUPLICATE" : "UNKNOWN", typeof d.field === "string" ? { field: d.field } : undefined);
  }
  return res;
}
