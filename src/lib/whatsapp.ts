// WhatsApp share links (PRD 04 §6, decision D7: links only, no API, nothing sent automatically; TRD 05 §7). Pure, client and server.

// spaces, NBSP, bidi marks and the separators people type or paste inside a phone number
const SEPARATORS = /[\s  ‎‏؜\-().]/g;

/**
 * A Sudanese mobile number in the form wa.me needs: "249" + 9 digits whose first is 1 or 9 (0912345678, +249 91 234 5678,
 * 00249…, 912345678; Arabic-Indic and Persian digits accepted). Anything else is null, never a guess.
 */
export function normalizeSudanPhone(input: string): string | null {
  const latin = input
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0))
    .replace(SEPARATORS, "");
  const digits = latin.startsWith("+") ? latin.slice(1) : latin.startsWith("00") ? latin.slice(2) : latin;
  if (!/^\d+$/.test(digits)) return null;
  let national: string;
  if (digits.length === 12 && digits.startsWith("249")) national = digits.slice(3);
  else if (digits.length === 10 && digits.startsWith("0")) national = digits.slice(1);
  else if (digits.length === 9) national = digits;
  else return null;
  return /^[19]\d{8}$/.test(national) ? `249${national}` : null;
}

/**
 * The wa.me link that opens the customer's chat with the text ready. No phone (null or blank): WhatsApp asks whom to send it to.
 * A phone that is not a Sudanese mobile number: null, so the screen asks for a correct one instead of opening a wrong chat.
 */
export function whatsappLink(phone: string | null | undefined, text: string): string | null {
  const q = `?text=${encodeURIComponent(text)}`;
  if (phone == null || phone.trim() === "") return `https://wa.me/${q}`;
  const n = normalizeSudanPhone(phone);
  return n ? `https://wa.me/${n}${q}` : null;
}

export type TemplateVars = Partial<Record<"customer_name" | "number" | "total" | "link", string>>;

const VARIABLE = /\{(customer_name|number|total|link)\}/g;

/** Fills {customer_name} {number} {total} {link} in one pass (a value is never re-read); a missing value is empty, any other {x} stays. */
export function renderTemplate(template: string, vars: TemplateVars): string {
  return template.replace(VARIABLE, (_, key: keyof TemplateVars) => vars[key] ?? "");
}

/**
 * Whether a document can be sent to this customer by WhatsApp, decided BEFORE anything is created (E4-I8): no phone, or a phone that is
 * not a Sudanese mobile number, disables the button with the reason (no share link is made for nothing).
 */
export function phoneState(phone: string | null | undefined): "ok" | "missing" | "invalid" {
  if (phone == null || phone.trim() === "") return "missing";
  return normalizeSudanPhone(phone) ? "ok" : "invalid";
}
