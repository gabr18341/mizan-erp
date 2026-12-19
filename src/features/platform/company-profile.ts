// «بيانات الشركة» (Mizan missing fields M3), pure: the company's legal identity as the page edits it and as company_profile_update takes it
// (migration 20270121000003). The server validates (and the companies checks are the last word); these rules let the page say what is wrong
// first, with the same limits.

export const PROFILE_FIELDS = [
  "legal_name", "name_en", "tax_number", "commercial_registration", "address", "city", "country", "phone", "email",
] as const;
export type ProfileField = (typeof PROFILE_FIELDS)[number];

/** What the page edits: one text per field ("" = not set). */
export type ProfileForm = Record<ProfileField, string>;
/** What company_profile_update takes: the fields that changed, a trimmed text or null (clears). */
export type ProfilePayload = Partial<Record<ProfileField, string | null>>;

/** The longest value the server keeps for each field (company_profile_update / the companies checks); phone and email have their own shape. */
export const PROFILE_MAX: Record<ProfileField, number> = {
  legal_name: 200, name_en: 200, tax_number: 40, commercial_registration: 60, address: 500, city: 100, country: 100, phone: 30, email: 254,
};

// control characters (tab and line break too: every field is one line on paper), the line and paragraph separators (U+2028, U+2029) and bidi
// overrides / isolates: refused by the server
const FORBIDDEN = /[\u0000-\u001F\u007F-\u009F\u2028\u2029\u202A-\u202E\u2066-\u2069]/;
const PHONE = /^[+0-9][0-9 ()+-]{3,29}$/;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
/** the server's trim: spaces and no-break spaces at both ends */
const trimText = (s: string) => s.replace(/^[\s\u00A0]+|[\s\u00A0]+$/g, "");
/** Arabic-Indic and Persian digits to Latin ones (the receipt printer's font may lack them; the server's phone shape is Latin only) */
const latinDigits = (s: string) => s.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0));
/** the fields typed with digits: Latin digits are kept */
const DIGIT_FIELDS: ReadonlySet<ProfileField> = new Set(["tax_number", "commercial_registration", "phone"]);

/** A field's value as it is sent: trimmed, Latin digits for the number fields; null when blank (clears it). */
export function cleanValue(field: ProfileField, raw: string): string | null {
  const v = trimText(DIGIT_FIELDS.has(field) ? latinDigits(raw) : raw);
  return v === "" ? null : v;
}

export type ProfileProblem = { code: "tooLong"; max: number } | { code: "control" | "phone" | "email" };

/** What is wrong with one field before it is sent; null = fine (blank = not set). */
export function profileProblem(field: ProfileField, raw: string): ProfileProblem | null {
  const v = cleanValue(field, raw);
  if (v === null) return null;
  if (FORBIDDEN.test(v)) return { code: "control" };
  if (field === "phone") return PHONE.test(v) ? null : { code: "phone" };
  if (field === "email") return [...v].length <= PROFILE_MAX.email && EMAIL.test(v) ? null : { code: "email" };
  return [...v].length > PROFILE_MAX[field] ? { code: "tooLong", max: PROFILE_MAX[field] } : null;
}

/** The stored row (companies, the nine columns) as the form shows it. */
export function storedProfile(row: Partial<Record<ProfileField, unknown>> | null | undefined): ProfileForm {
  return Object.fromEntries(PROFILE_FIELDS.map((f) => [f, typeof row?.[f] === "string" ? (row[f] as string) : ""])) as ProfileForm;
}

/**
 * The payload of the form against what is stored: only the fields whose cleaned value changed ("a key not sent stays", so another tab's
 * change to another field is kept), blank = null. {} when nothing changed.
 */
export function profilePayload(form: ProfileForm, stored: ProfileForm): ProfilePayload {
  const out: ProfilePayload = {};
  for (const f of PROFILE_FIELDS) {
    const next = cleanValue(f, form[f]);
    if (next !== cleanValue(f, stored[f])) out[f] = next;
  }
  return out;
}

/** The server's field errors ({field, code}) of a refused save, by field. */
export function serverProfileErrors(detail: unknown): Partial<Record<ProfileField, string>> {
  const errors = (detail as { errors?: { field?: unknown; code?: unknown }[] } | undefined)?.errors;
  const out: Partial<Record<ProfileField, string>> = {};
  for (const e of Array.isArray(errors) ? errors : []) {
    if ((PROFILE_FIELDS as readonly unknown[]).includes(e?.field) && typeof e?.code === "string") out[e.field as ProfileField] = e.code;
  }
  return out;
}

/** «أكمل بيانات شركتك» (M3 item 6): taxes are on (settings.tax_enabled) and no tax number prints on the invoices. */
export function profileIncomplete(company: { tax_enabled?: unknown; tax_number?: unknown } | null | undefined): boolean {
  return company?.tax_enabled === true && (typeof company.tax_number !== "string" || company.tax_number.trim() === "");
}
