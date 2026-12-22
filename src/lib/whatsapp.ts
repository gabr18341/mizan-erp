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
    // a national trunk zero written in brackets after the country code («+44 (0) 20 …») is not dialled from abroad (nav N1 re-review N2)
    .replace(/^(\s*(?:\+|00)\s*\d{1,3})\s*\(\s*0\s*\)/, "$1")
    .replace(SEPARATORS, "");
  const digits = latin.startsWith("+") ? latin.slice(1) : latin.startsWith("00") ? latin.slice(2) : latin;
  if (!/^\d+$/.test(digits)) return null;
  let national: string;
  if (digits.length === 12 && digits.startsWith("249")) national = digits.slice(3);
  // +249 0912345678: the trunk 0 kept after the country code (common in Sudan) is dropped (nav round N1, review I2)
  else if (digits.length === 13 && digits.startsWith("2490") && latin !== digits) national = digits.slice(4);
  else if (digits.length === 10 && digits.startsWith("0")) national = digits.slice(1);
  else if (digits.length === 9) national = digits;
  else return null;
  return /^[19]\d{8}$/.test(national) ? `249${national}` : null;
}

/**
 * Any phone wa.me can open, as its digits (country code first, no +): a Sudanese number in any local or international form
 * (normalizeSudanPhone), or an international number written with its country code (+ or 00) in E.164 form: 8–15 digits, the first
 * not 0 (nav round N1, review I2: wa.me works for every country). A local number that is not Sudanese is null: it has no country.
 */
export function normalizePhone(input: string): string | null {
  const sudan = normalizeSudanPhone(input);
  if (sudan) return sudan;
  const latin = input
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0))
    // a national trunk zero written in brackets after the country code («+44 (0) 20 …») is not dialled from abroad (nav N1 re-review N2)
    .replace(/^(\s*(?:\+|00)\s*\d{1,3})\s*\(\s*0\s*\)/, "$1")
    .replace(SEPARATORS, "");
  const digits = latin.startsWith("+") ? latin.slice(1) : latin.startsWith("00") ? latin.slice(2) : null;
  // a Sudanese country code that normalizeSudanPhone refused is not a mobile: never passed on as "international"
  if (digits === null || digits.startsWith("249")) return null;
  return /^[1-9]\d{7,14}$/.test(digits) ? digits : null;
}

/**
 * The wa.me link that opens the customer's chat with the text ready. No phone (null or blank): WhatsApp asks whom to send it to.
 * A phone wa.me cannot open (normalizePhone null): null, so the screen asks for a correct one instead of opening a wrong chat.
 */
export function whatsappLink(phone: string | null | undefined, text: string): string | null {
  const q = `?text=${encodeURIComponent(text)}`;
  if (phone == null || phone.trim() === "") return `https://wa.me/${q}`;
  const n = normalizePhone(phone);
  return n ? `https://wa.me/${n}${q}` : null;
}

export type TemplateVars = Partial<Record<"customer_name" | "number" | "total" | "link" | "date" | "overdue", string>>;

const VARIABLE = /\{(customer_name|number|total|link|date|overdue)\}/g;

/**
 * Fills {customer_name} {number} {total} {link} {date} {overdue} in one pass (a value is never re-read, so a name that contains «{date}» stays as
 * typed; every occurrence is filled); a missing value is empty, any other {x} stays.
 */
export function renderTemplate(template: string, vars: TemplateVars): string {
  return template.replace(VARIABLE, (_, key: keyof TemplateVars) => vars[key] ?? "");
}

/**
 * A message that carries a document must carry its link (nav N4a review I1): a company text saved without {link} (before the settings page
 * refused it, or written elsewhere) gets the link on a line of its own at the end, so the customer always receives the document.
 */
export function withLinkPlaceholder(template: string): string {
  return template.includes("{link}") ? template : `${template.trimEnd()}\n{link}`;
}

/** A statement's text carries its balance (nav N4a re-review N3): a stored text without {total} gets it on a line of its own at the end. */
export function withTotalPlaceholder(template: string): string {
  return template.includes("{total}") ? template : `${template.trimEnd()}\n{total}`;
}

/**
 * Whether a document can be sent to this customer by WhatsApp, decided BEFORE anything is created (E4-I8): no phone, or a phone wa.me
 * cannot open (normalizePhone), disables the button with the reason (no share link is made for nothing).
 */
export function phoneState(phone: string | null | undefined): "ok" | "missing" | "invalid" {
  if (phone == null || phone.trim() === "") return "missing";
  return normalizePhone(phone) ? "ok" : "invalid";
}
