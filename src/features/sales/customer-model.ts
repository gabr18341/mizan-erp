// The customer form's pure rules (nav round N1): the phone as the WhatsApp link builder reads it, the limit and terms as the RPC takes
// them, and the change set an edit sends (customer_upsert changes only the keys present; a json null clears a field). Client and server.
import { parseAmountInput } from "@/lib/money/parse";
import { normalizePhone } from "@/lib/whatsapp";
import type { Currency } from "@/types/sales";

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
