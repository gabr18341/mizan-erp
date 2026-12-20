// The search term of a tax number or commercial registration, shared by the customers and the suppliers searches (pure, browser-safe):
// both kinds store the two numbers as typed with ASCII digits (customer_upsert, supplier_upsert, the imports), so one rule finds them.

/** Arabic-Indic and Persian digits as ASCII (the server stores phones, tax numbers and registrations with ASCII digits). */
export const asciiDigits = (s: string) => s.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0));

/**
 * The whole search as a tax number or commercial registration is stored (wave-2 fix, M5): its digits ASCII, its separators kept ('-', '/'
 * and the like), safe inside a PostgREST or-filter: a comma, bracket, quote, backslash, wildcard or colon is dropped, and a run of blanks or
 * dots (unsafe in the filter) becomes '_', the pattern's one character. null when nothing is left.
 */
export function identityTerm(q: string): string | null {
  const v = asciiDigits(q).trim().replace(/[,()"'\\*%:]/g, "").replace(/[\s.]+/g, "_").replace(/^_+|_+$/g, "").slice(0, 50);
  return v.length > 0 ? v : null;
}
