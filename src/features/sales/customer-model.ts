// The customer form's pure rules (nav round N1): the phone as the WhatsApp link builder reads it, the limit and terms as the RPC takes
// them, and the change set an edit sends (customer_upsert changes only the keys present; a json null clears a field). Client and server.
import { parseAmountInput } from "@/lib/money/parse";
import { normalizeSudanPhone } from "@/lib/whatsapp";
import type { Currency } from "@/types/sales";

/**
 * A phone as typed, checked and put in the one form the app stores:
 * - sudan: a Sudanese mobile (what wa.me needs, src/lib/whatsapp.ts) stored as +249XXXXXXXXX: the WhatsApp buttons work;
 * - other: an international (or Sudanese landline) number written with its country code (+ or 00), stored as +<digits>: saved, but the
 *   WhatsApp buttons only open Sudanese mobile numbers, so the form says so;
 * - invalid: anything else (a local number that is not a Sudanese mobile, letters); empty: no phone.
 * Arabic-Indic digits and the usual separators (spaces, dashes, dots, brackets) are accepted.
 */
export type PhoneCheck = { kind: "empty" | "invalid"; value: null } | { kind: "sudan" | "other"; value: string };

const SEPARATORS = /[\s ‎‏؜\-().]/g;

export function checkCustomerPhone(input: string | null | undefined): PhoneCheck {
  const raw = (input ?? "").trim();
  if (raw === "") return { kind: "empty", value: null };
  const sudan = normalizeSudanPhone(raw);
  if (sudan) return { kind: "sudan", value: `+${sudan}` };
  const latin = raw.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0)).replace(SEPARATORS, "");
  const digits = latin.startsWith("+") ? latin.slice(1) : latin.startsWith("00") ? latin.slice(2) : null;
  // E.164: a country code and at most 15 digits in all; at least 8 for a real number
  if (digits !== null && /^[1-9]\d{7,14}$/.test(digits)) return { kind: "other", value: `+${digits}` };
  return { kind: "invalid", value: null };
}

/** A credit limit as typed: "" = no limit (null); else a decimal >= 0 with at most 2 decimals (SDG) or 4 (USD), as the RPC accepts. */
export function parseCreditLimit(text: string, currency: Currency): { ok: true; value: string | null } | { ok: false } {
  if (text.trim() === "") return { ok: true, value: null };
  const v = parseAmountInput(text);
  if (v === null || v.startsWith("-")) return { ok: false };
  const decimals = v.split(".")[1]?.length ?? 0;
  if (decimals > (currency === "USD" ? 4 : 2) || Number(v) >= 1e16) return { ok: false };
  return { ok: true, value: v };
}

/** Payment terms in days as typed: "" = none (null); else a whole number 0..3650. */
export function parseTermsDays(text: string): { ok: true; value: number | null } | { ok: false } {
  const t = text.trim().replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660));
  if (t === "") return { ok: true, value: null };
  if (!/^\d{1,4}$/.test(t) || Number(t) > 3650) return { ok: false };
  return { ok: true, value: Number(t) };
}

/** What the form edits, as the server last returned it (null = empty). */
export type CustomerValues = {
  name: string; code: string; phone: string | null; address: string | null; currency: Currency; creditLimit: string | null;
  paymentTermsDays: number | null; priceListId: string | null; branchIds: string[]; notes: string | null;
};

/** The change set of an edit: only the keys whose value differs (branches compared as a set). A new customer sends every key that has a value. */
export function customerChanges(before: CustomerValues | null, after: CustomerValues): Partial<CustomerValues> {
  const out: Partial<CustomerValues> = {};
  const set = <K extends keyof CustomerValues>(k: K) => { out[k] = after[k]; };
  const keys: (keyof CustomerValues)[] = ["name", "code", "phone", "address", "currency", "creditLimit", "paymentTermsDays", "priceListId", "notes"];
  for (const k of keys) {
    if (before === null) {
      if (after[k] !== null && after[k] !== "") set(k);
    } else if (k === "creditLimit" ? !sameDecimal(before.creditLimit, after.creditLimit) : before[k] !== after[k]) set(k);
  }
  const sameBranches = before !== null && before.branchIds.length === after.branchIds.length && before.branchIds.every((b) => after.branchIds.includes(b));
  if (before === null ? after.branchIds.length > 0 : !sameBranches) set("branchIds");
  return out;
}

function sameDecimal(a: string | null, b: string | null): boolean {
  if (a === null || b === null) return a === b;
  return Number(a) === Number(b);
}
