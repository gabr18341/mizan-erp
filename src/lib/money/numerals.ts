// Typed quantities, counts and offsets (NOT money amounts: those go through parseAmountInput in ./parse, unchanged).
// Ruling R41: the server refuses a decimal comma, so an ASCII comma is REFUSED here too (never guessed as thousands or decimal).
// U+066C (Arabic thousands separator) is stripped; U+066B (Arabic decimal separator) and "." are the decimal point;
// Arabic-Indic and Persian digits are accepted. Pure, no decimal.js.

/**
 * "٣٫٥" -> "3.5", "١٬٥٠٠" -> "1500", junk dropped, only the first dot kept. A comma (ASCII or Arabic U+060C) is kept as ","
 * so quantityProblem can report it; it never becomes a point.
 */
export function normalizeQuantity(text: string): string {
  const latin = text
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0))
    .replace(/٬/g, "")
    .replace(/٫/g, ".")
    .replace(/[،,]/g, ",");
  const kept = latin.replace(/[^0-9.,]/g, "");
  const dot = kept.indexOf(".");
  return dot === -1 ? kept : kept.slice(0, dot + 1) + kept.slice(dot + 1).replace(/\./g, "");
}

export type QuantityProblem = "comma" | "decimals" | null;

/** What is wrong with a typed quantity: a comma (refused), or more decimal places than the unit allows. */
export function quantityProblem(text: string, decimals?: number): QuantityProblem {
  const n = normalizeQuantity(text);
  if (n.includes(",")) return "comma";
  if (decimals !== undefined) {
    const dot = n.indexOf(".");
    if (dot !== -1 && n.length - dot - 1 > decimals) return "decimals";
  }
  return null;
}
