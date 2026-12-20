// A supplier's legal, contact and bank data (Mizan missing fields M6; migration 20270121000006), pure and browser-safe: the values as the
// supplier form holds them, the same normal form and rules the server applies (private.supplier_identity_value), the keys supplier_upsert
// takes (only what changed: a key not sent stays on the server, null clears it), the duplicate warnings it answers with, and the payment
// screen's notice of a recent change of the bank data. The server is the authority; these rules let the form say what is wrong first.
import type { Warning } from "@/lib/actions/result";

/** The four columns of suppliers (read with the supplier) and the three of supplier_bank (read with a bank right only). */
export const SUPPLIER_ID_FIELDS = ["tax_number", "commercial_registration", "contact_name", "email"] as const;
export const SUPPLIER_BANK_FIELDS = ["bank_name", "bank_account_no", "iban"] as const;
export type SupplierIdField = (typeof SUPPLIER_ID_FIELDS)[number];
export type SupplierBankField = (typeof SUPPLIER_BANK_FIELDS)[number];
export type SupplierExtraField = SupplierIdField | SupplierBankField;

/** What the form edits: one text per field ("" = none). */
export type SupplierExtraForm = Record<SupplierExtraField, string>;
export const EMPTY_SUPPLIER_EXTRA: SupplierExtraForm = {
  tax_number: "", commercial_registration: "", contact_name: "", email: "", bank_name: "", bank_account_no: "", iban: "",
};

/** The longest value the server keeps (the suppliers / supplier_bank checks). The IBAN's own shape bounds it (15..34). */
export const SUPPLIER_EXTRA_MAX: Record<SupplierExtraField, number> = {
  tax_number: 40, commercial_registration: 60, contact_name: 200, email: 254, bank_name: 100, bank_account_no: 40, iban: 34,
};

/** Unicode blanks and the marks private.trim_ws removes at the ends (control characters, bidi marks, zero-width characters, the BOM). */
const EDGE = /^[\u0001-\u0020\u007f-\u00a0\u00ad\u034f\u061c\u115f\u1160\u1680\u17b4\u17b5\u180b-\u180f\u2000-\u200f\u2028-\u202f\u205f-\u206f\u3000\u3164\ufe00-\ufe0f\ufeff\uffa0\ufff0-\ufffb]+|[\u0001-\u0020\u007f-\u00a0\u00ad\u034f\u061c\u115f\u1160\u1680\u17b4\u17b5\u180b-\u180f\u2000-\u200f\u2028-\u202f\u205f-\u206f\u3000\u3164\ufe00-\ufe0f\ufeff\uffa0\ufff0-\ufffb]+$/g;
const trimWs = (s: string) => s.replace(EDGE, "");
/** Arabic-Indic and Persian digits to ASCII ones (typed on an Arabic keyboard, the same number). */
export const asciiDigits = (s: string) => s.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0));
// control characters (tab and line break too), line / paragraph separators and bidi overrides / isolates: refused by the server
const FORBIDDEN = /[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]/;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const ACCOUNT = /^[+]?[0-9A-Za-z]([0-9A-Za-z /.-]*[0-9A-Za-z])?$/;
const IBAN = /^[A-Z]{2}[0-9]{2}[0-9A-Z]{11,30}$/;

/**
 * A field's value as the server stores it: trimmed; the tax number and the registration with ASCII digits (as a customer's, wave-2 fix); an
 * account number in ASCII digits with single blanks; an IBAN compact, upper case. null = blank (clears it).
 */
export function cleanSupplierValue(field: SupplierExtraField, raw: string | null | undefined): string | null {
  let v = trimWs(raw ?? "");
  if (field === "tax_number" || field === "commercial_registration") v = asciiDigits(v);
  if (field === "bank_account_no") v = asciiDigits(v).replace(/[\s\u00a0]+/g, " ");
  if (field === "iban") v = asciiDigits(v).replace(/[\s\u00a0-]+/g, "").toUpperCase();
  return v === "" ? null : v;
}

/** The ISO 13616 check of an IBAN in its stored form (private.iban_valid): the first four characters moved to the end, letters as 10..35, mod 97 = 1. */
export function ibanValid(iban: string): boolean {
  if (!IBAN.test(iban)) return false;
  const digits = (iban.slice(4) + iban.slice(0, 4)).replace(/[A-Z]/g, (ch) => String(ch.charCodeAt(0) - 55));
  let rest = 0;
  for (const d of digits) rest = (rest * 10 + Number(d)) % 97;
  return rest === 1;
}

/** The server's error codes: invalid (shape, length, a forbidden character) and, for an IBAN of the right shape with wrong check digits, checksum. */
export type SupplierExtraProblem = "invalid" | "checksum";

/** What is wrong with one field before it is sent (the server's rules); null = fine (blank = none). */
export function supplierFieldProblem(field: SupplierExtraField, raw: string): SupplierExtraProblem | null {
  const v = cleanSupplierValue(field, raw);
  if (v === null) return null;
  const len = [...v].length;
  switch (field) {
    case "email": return len <= SUPPLIER_EXTRA_MAX.email && EMAIL.test(v) && !FORBIDDEN.test(v) ? null : "invalid";
    case "bank_account_no": return len <= SUPPLIER_EXTRA_MAX.bank_account_no && ACCOUNT.test(v) ? null : "invalid";
    case "iban": return !IBAN.test(v) ? "invalid" : ibanValid(v) ? null : "checksum";
    default: return len <= SUPPLIER_EXTRA_MAX[field] && !FORBIDDEN.test(v) ? null : "invalid";
  }
}

/** Every problem of the form, by field (only the fields `fields` names: the bank fields are checked only where the form shows them). */
export function supplierExtraProblems(form: SupplierExtraForm, fields: readonly SupplierExtraField[]): Partial<Record<SupplierExtraField, SupplierExtraProblem>> {
  const out: Partial<Record<SupplierExtraField, SupplierExtraProblem>> = {};
  for (const f of fields) {
    const p = supplierFieldProblem(f, form[f]);
    if (p) out[f] = p;
  }
  return out;
}

/** The stored values as the form shows them (none = ""). */
export function storedSupplierExtra(supplier: { taxNumber: string | null; commercialRegistration: string | null; contactName: string | null; email: string | null } | null,
  bank: { bankName: string | null; bankAccountNo: string | null; iban: string | null } | null): SupplierExtraForm {
  return {
    tax_number: supplier?.taxNumber ?? "", commercial_registration: supplier?.commercialRegistration ?? "", contact_name: supplier?.contactName ?? "",
    email: supplier?.email ?? "", bank_name: bank?.bankName ?? "", bank_account_no: bank?.bankAccountNo ?? "", iban: bank?.iban ?? "",
  };
}

/**
 * The new keys of supplier_upsert from the form against what is stored: only the fields whose cleaned value changed (a key not sent stays,
 * so a save of the name re-sends no bank value and is warned of no duplicate), blank = null. `fields` = the fields this form shows (a member
 * who may not read the bank data sends none of its keys).
 */
export function supplierExtraPayload(form: SupplierExtraForm, stored: SupplierExtraForm, fields: readonly SupplierExtraField[]): Partial<Record<SupplierExtraField, string | null>> {
  const out: Partial<Record<SupplierExtraField, string | null>> = {};
  for (const f of fields) {
    const next = cleanSupplierValue(f, form[f]);
    if (next !== cleanSupplierValue(f, stored[f])) out[f] = next;
  }
  return out;
}

/**
 * A tax number or commercial registration already held by another supplier (supplier_upsert's warnings: saved all the same; the server's
 * {code: TAX_NUMBER_IN_USE | COMMERCIAL_REGISTRATION_IN_USE, field, party_id, party_code, party_name, count}).
 */
export type SupplierDuplicate = { field: "tax_number" | "commercial_registration"; supplierId: string; supplierCode: string; supplierName: string };

/** The duplicate warnings of a save, in the order the server gave them; other warnings are not ours. */
export function supplierDuplicates(warnings: readonly Warning[] | undefined): SupplierDuplicate[] {
  const out: SupplierDuplicate[] = [];
  for (const w of warnings ?? []) {
    if (w.code !== "TAX_NUMBER_IN_USE" && w.code !== "COMMERCIAL_REGISTRATION_IN_USE") continue;
    // the customers' shape too (final fix round): the holder is party_id / party_code / party_name (+ count, not shown here)
    const d = (w.detail ?? {}) as Record<string, unknown>;
    if (typeof d.party_id !== "string") continue;
    out.push({
      field: w.code === "TAX_NUMBER_IN_USE" ? "tax_number" : "commercial_registration", supplierId: d.party_id,
      supplierCode: typeof d.party_code === "string" ? d.party_code : "", supplierName: typeof d.party_name === "string" ? d.party_name : "",
    });
  }
  return out;
}

/**
 * How long the payment screen warns after the bank data changed (decision E of the migration): 30 days. A fraudulent «our account
 * changed» is used at once, on the next payment, and the real supplier, unpaid, chases within his usual terms; the warning shows on
 * every payment in the window (a second payer is warned too), and the window does not depend on which branches' payments the payer reads.
 */
export const BANK_CHANGE_DAYS = 30;

/** Whether a bank change at `changedAt` (ISO) is recent at `now`: within the last `days` days (a stamp in the future, a skewed clock, counts). */
export function bankChangeRecent(changedAt: string | null | undefined, now: Date, days: number = BANK_CHANGE_DAYS): boolean {
  if (!changedAt) return false;
  const at = Date.parse(changedAt);
  if (Number.isNaN(at)) return false;
  return now.getTime() - at < days * 86_400_000;
}

/**
 * A member as the screens name one (StockApproval / SaleApproval: `email ?? role label`): the e-mail they were invited with, else their
 * role's label - the owner's own row has no e-mail and is «المالك» - so a known member is always named; null only when nothing is known.
 */
export function memberName(email: string | null | undefined, role: string | null | undefined, roleLabel: (role: string) => string): string | null {
  if (email) return email;
  return role ? roleLabel(role) : null;
}

/**
 * The payment screen's notice of recent bank data (the page builds it): the company's day, the member, the bank data now, and whether it
 * was entered for the first time (`entered`: said as information) or changed (`changed`: the warning, confirm the account first).
 */
export type BankChange = { kind: "entered" | "changed"; day: string; by: string | null; bankName: string | null; accountNo: string | null; iban: string | null };

/**
 * The notice when the bank data was entered or changed within the last `days` days; null otherwise. `by` = the member named as
 * memberName names them (`roleLabel` turns a role code into its label; without it a member with no e-mail is not named). `kind` = entered
 * only when the stamp is the data's first entry (supplier_bank.bank_first_entry); anything else, an unknown one too, is a change.
 */
export function bankChangeNotice(
  bank: { changedAt: string; changedByName: string | null; changedByRole?: string | null; firstEntry?: boolean } | null | undefined, now: Date,
  opts: { roleLabel?: (role: string) => string; days?: number } = {},
): { at: string; by: string | null; kind: BankChange["kind"] } | null {
  if (!bank || !bankChangeRecent(bank.changedAt, now, opts.days ?? BANK_CHANGE_DAYS)) return null;
  const by = opts.roleLabel ? memberName(bank.changedByName, bank.changedByRole, opts.roleLabel) : bank.changedByName;
  return { at: bank.changedAt, by, kind: bank.firstEntry === true ? "entered" : "changed" };
}

/** The day (YYYY-MM-DD) of an instant in the company's time zone (a change late in the evening in Khartoum is that day, not UTC's). */
export function zonedDay(iso: string, timeZone: string): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  try {
    return new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(d);
  } catch {
    return iso.slice(0, 10);
  }
}
