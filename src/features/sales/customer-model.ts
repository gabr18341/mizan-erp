// The customer form's pure rules (nav round N1): the phone as the WhatsApp link builder reads it, the limit and terms as the RPC takes
// them, and the change set an edit sends (customer_upsert changes only the keys present; a json null clears a field). Client and server.
import { parseAmountInput } from "@/lib/money/parse";
import { normalizePhone } from "@/lib/whatsapp";
import type { Warning } from "@/lib/actions/result";
import type { Currency, CustomerType, DuplicateIdentity } from "@/types/sales";

/**
 * A phone as typed, checked and put in the one form the app stores, +<country code><number> (E.164), which the WhatsApp link builder
 * (src/lib/whatsapp.ts normalizePhone) opens for every country (nav round N1, review I2):
 * - sudan: a Sudanese number in any local or international form (0912345678, 912345678, +249 91…, 00249…, +249 0912345678), stored
 *   as +249XXXXXXXXX;
 * - other: an international number written with its country code (+ or 00), 8–15 digits, stored as +<digits>;
 * - invalid: anything else (a local number that is not Sudanese has no country; letters); empty: no phone.
 * Arabic-Indic digits and the usual separators (spaces, dashes, dots, brackets) are accepted.
 */
export type PhoneCheck = { kind: "empty" | "invalid"; value: null } | { kind: "sudan" | "other"; value: string };

export function checkCustomerPhone(input: string | null | undefined): PhoneCheck {
  const raw = (input ?? "").trim();
  if (raw === "") return { kind: "empty", value: null };
  const n = normalizePhone(raw);
  if (!n) return { kind: "invalid", value: null };
  return { kind: n.startsWith("249") ? "sudan" : "other", value: `+${n}` };
}

/** A credit limit as typed: "" = no limit (null); else a decimal >= 0 with at most 2 decimals (SDG) or 4 (USD), as the RPC accepts. */
export function parseCreditLimit(text: string, currency: Currency): { ok: true; value: string | null } | { ok: false } {
  if (text.trim() === "") return { ok: true, value: null };
  const v = parseAmountInput(text);
  if (v === null || v.startsWith("-")) return { ok: false };
  const decimals = v.split(".")[1]?.length ?? 0;
  // below 10^11: the RPC payload carries it as a JSON number, exact to 15 significant digits (review M9)
  if (decimals > (currency === "USD" ? 4 : 2) || (v.split(".")[0].replace(/^0+/, "").length > 11)) return { ok: false };
  return { ok: true, value: v };
}

/** Payment terms in days as typed: "" = none (null); else a whole number 0..3650. */
export function parseTermsDays(text: string): { ok: true; value: number | null } | { ok: false } {
  const t = text.trim().replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660));
  if (t === "") return { ok: true, value: null };
  if (!/^\d{1,4}$/.test(t) || Number(t) > 3650) return { ok: false };
  return { ok: true, value: Number(t) };
}

/**
 * What the form edits, as the server last returned it (null = empty). M5: the type and the legal data are optional here: a form that does not
 * carry one (undefined on both sides) never sends it.
 */
export type CustomerValues = {
  name: string; code: string; phone: string | null; address: string | null; currency: Currency; creditLimit: string | null;
  paymentTermsDays: number | null; priceListId: string | null; branchIds: string[]; notes: string | null;
  customerType?: CustomerType; taxNumber?: string | null; commercialRegistration?: string | null; nationalId?: string | null;
  contactName?: string | null; email?: string | null;
  // T009
  city?: string | null; categoryId?: string | null; phone2?: string | null; whatsapp?: string | null; nameEn?: string | null; passportNo?: string | null;
};

/**
 * The change set of an edit: only the keys whose value differs (branches compared as a set). A new customer sends every key that has a value.
 * M5 (fix round 1, I1): the three legal numbers are compared as stored (checkLegalText: trimmed, Latin digits), so a number stored with
 * Arabic-Indic digits that the user did not touch is never sent back.
 */
export function customerChanges(before: CustomerValues | null, after: CustomerValues): Partial<CustomerValues> {
  const out: Partial<CustomerValues> = {};
  const set = <K extends keyof CustomerValues>(k: K) => { out[k] = after[k]; };
  const keys: (keyof CustomerValues)[] = ["name", "code", "phone", "address", "currency", "creditLimit", "paymentTermsDays", "priceListId", "notes",
    "customerType", "taxNumber", "commercialRegistration", "nationalId", "contactName", "email", "city", "categoryId", "phone2", "whatsapp", "nameEn", "passportNo"];
  for (const k of keys) {
    if (after[k] === undefined) continue; // M5: a key the form does not carry
    if (before === null) {
      if (after[k] !== null && after[k] !== "") set(k);
    } else if (k === "creditLimit" ? !sameDecimal(before.creditLimit, after.creditLimit)
      : k === "taxNumber" || k === "commercialRegistration" || k === "nationalId" || k === "passportNo" ? !sameLegalNumber(k, before[k], after[k])
      : (before[k] ?? null) !== after[k]) set(k);
  }
  const sameBranches = before !== null && before.branchIds.length === after.branchIds.length && before.branchIds.every((b) => after.branchIds.includes(b));
  if (before === null ? after.branchIds.length > 0 : !sameBranches) set("branchIds");
  return out;
}

function sameDecimal(a: string | null, b: string | null): boolean {
  if (a === null || b === null) return a === b;
  return Number(a) === Number(b);
}

/** Two legal numbers as the server stores them (checkLegalText's cleaning; a value it would refuse is compared as it is). */
function sameLegalNumber(field: "taxNumber" | "commercialRegistration" | "nationalId" | "passportNo", a: string | null | undefined, b: string | null | undefined): boolean {
  const stored = (v: string | null | undefined) => {
    const c = checkLegalText(field, v);
    return c.ok ? c.value : v;
  };
  return stored(a) === stored(b);
}

// ------------------------------------------------------------------ M5: the customer's type and legal data (migration 20270121000005)

/** The type a new customer starts with: a wholesale company sells to companies, any other to individuals (the server's own default). */
export function defaultCustomerType(activityType: string | null | undefined): CustomerType {
  return activityType === "wholesale" ? "company" : "individual";
}

export type LegalField = "taxNumber" | "commercialRegistration" | "contactName" | "nationalId" | "passportNo";

/** The fields of each type: a company's tax number, registration and contact person; an individual's national ID. The e-mail is for both. */
const OWN: Record<CustomerType, readonly LegalField[]> = {
  company: ["taxNumber", "commercialRegistration", "contactName"],
  individual: ["nationalId", "passportNo"],
};

/**
 * The legal fields the form shows for a type: its own, and any other that holds a value in one of `sources` - the stored customer (nothing
 * stored is hidden, so it can be read and cleared) and what the user has typed (fix round 1, I3: a value typed before the type is switched
 * stays on screen, and is sent, until it is cleared). The database accepts any field on any type (decision B).
 */
export function legalFieldsShown(type: CustomerType, ...sources: Partial<Record<LegalField, string | null | undefined>>[]): LegalField[] {
  const all: LegalField[] = ["taxNumber", "commercialRegistration", "contactName", "nationalId", "passportNo"];
  return all.filter((f) => OWN[type].includes(f) || sources.some((values) => (values[f] ?? "").trim() !== ""));
}

/** The longest value of each text the server accepts (the columns' checks). */
export const LEGAL_MAX = { taxNumber: 40, commercialRegistration: 60, nationalId: 40, contactName: 200, email: 254, city: 100, nameEn: 200, passportNo: 40 } as const;
export type LegalTextField = keyof typeof LEGAL_MAX;

// control characters (tab and line breaks too), line / paragraph separators, bidi overrides and isolates: refused by the server (M3's rule)
const CONTROL = /[\u0000-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]/;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

/** Arabic-Indic and Persian digits to Latin ones (as the company's own tax number, M3: a receipt printer's font may lack them). */
const latinDigits = (s: string) => s.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0));
const NUMBER_FIELDS: ReadonlySet<LegalTextField> = new Set(["taxNumber", "commercialRegistration", "nationalId", "passportNo"]);

/**
 * A legal text as typed: trimmed (spaces and no-break spaces, as the server trims it), Latin digits in the three number fields; "" = none
 * (null); invalid = the server would refuse it (too long in characters, a control / separator / bidi character, an e-mail's shape).
 */
export function checkLegalText(field: LegalTextField, text: string | null | undefined): { ok: true; value: string | null } | { ok: false } {
  const raw = NUMBER_FIELDS.has(field) ? latinDigits(text ?? "") : (text ?? "");
  const v = raw.replace(/^[\s\u00a0]+|[\s\u00a0]+$/g, "");
  if (v === "") return { ok: true, value: null };
  if ([...v].length > LEGAL_MAX[field] || CONTROL.test(v)) return { ok: false };
  if (field === "email" && !EMAIL.test(v)) return { ok: false };
  return { ok: true, value: v };
}

/**
 * The duplicate-number warnings of a customer_upsert answer (M5 decision E), in the server's order; anything else is ignored. One shape with
 * the suppliers' (final fix round): {code: TAX_NUMBER_IN_USE | COMMERCIAL_REGISTRATION_IN_USE, field, party_id, party_code, party_name, count}.
 */
export function duplicateWarnings(warnings: readonly Warning[] | undefined): DuplicateIdentity[] {
  const out: DuplicateIdentity[] = [];
  for (const w of warnings ?? []) {
    const field = DUPLICATE_FIELD[w.code];
    const d = (w.detail ?? {}) as Record<string, unknown>;
    if (!field || (d.field !== undefined && d.field !== field)) continue;
    if (typeof d.party_id !== "string" || typeof d.party_code !== "string" || typeof d.party_name !== "string") continue;
    out.push({ field, customerId: d.party_id, customerCode: d.party_code, customerName: d.party_name,
      count: typeof d.count === "number" && d.count > 0 ? d.count : 1 });
  }
  return out;
}

/** The field each duplicate-number warning code names (the codes customer_upsert and supplier_upsert answer). */
const DUPLICATE_FIELD: Readonly<Record<string, DuplicateIdentity["field"] | undefined>> = {
  TAX_NUMBER_IN_USE: "tax_number", COMMERCIAL_REGISTRATION_IN_USE: "commercial_registration",
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** The largest holder count a duplicates parameter carries (the server counts customers; a larger number in a URL is not believed). */
export const DUP_COUNT_MAX = 100000;

/**
 * The warnings of a NEW customer carried to his page (the form moves there after the create):
 * "tax_number:<id>:<count>,commercial_registration:<id>:<count>" (fix round 1, I2: the count travels, so «and N others» is kept). Only the
 * other customer's id and the count travel; the page reads his name under RLS (nothing the reader could not read already).
 */
export function duplicatesParam(list: readonly DuplicateIdentity[]): string {
  return list.map((d) => `${d.field}:${d.customerId}:${Math.min(Math.max(Math.trunc(d.count), 1), DUP_COUNT_MAX)}`).join(",");
}

/**
 * The parameter read back: well-formed entries only, at most one per field. The count is a whole number 1..DUP_COUNT_MAX in plain digits;
 * absent (a link of the first form, "<field>:<id>") or malformed, it reads as 1 (the one customer named).
 */
export function parseDuplicatesParam(value: string | string[] | undefined): { field: DuplicateIdentity["field"]; customerId: string; count: number }[] {
  if (typeof value !== "string") return [];
  const out: { field: DuplicateIdentity["field"]; customerId: string; count: number }[] = [];
  for (const part of value.split(",").slice(0, 2)) {
    const [field, id, n, ...rest] = part.split(":");
    if ((field === "tax_number" || field === "commercial_registration") && id && UUID.test(id) && rest.length === 0 && !out.some((o) => o.field === field)) {
      const count = n !== undefined && /^[1-9][0-9]{0,5}$/.test(n) && Number(n) <= DUP_COUNT_MAX ? Number(n) : 1;
      out.push({ field, customerId: id, count });
    }
  }
  return out;
}

/**
 * The address of a customer's page without the one-time `dup` parameter (wave-2 fix): the notice is said once, on the page the create moved
 * to; the form keeps it while the page stays open, and a reload or a later edit no longer shows it. The other parameters (saved, return,
 * focus) are kept in their order. null = no `dup` there (nothing to replace).
 */
export function withoutDupParam(pathname: string, search: string): string | null {
  const params = new URLSearchParams(search);
  if (!params.has("dup")) return null;
  params.delete("dup");
  const rest = params.toString();
  return rest ? `${pathname}?${rest}` : pathname;
}

/**
 * The duplicate notice of a new customer's page: the parameter's entries with the other customers the reader can see (read under RLS; one
 * he cannot see, or the customer himself, is left out), each with the count the save answered.
 */
export function duplicatesFromParam(entries: readonly { field: DuplicateIdentity["field"]; customerId: string; count: number }[],
  refs: readonly { id: string; code: string; name: string }[], self: string): DuplicateIdentity[] {
  return entries.flatMap((d) => {
    const ref = d.customerId === self ? undefined : refs.find((r) => r.id === d.customerId);
    return ref ? [{ field: d.field, customerId: ref.id, customerCode: ref.code, customerName: ref.name, count: d.count }] : [];
  });
}
