// Typed quantities, counts and offsets (NOT money amounts: those go through parseAmountInput in ./parse, unchanged).
// Ruling R41a (amends R41): an ASCII comma (and the Arabic comma U+060C) is REFUSED, never guessed as thousands or decimal;
// U+066C (Arabic thousands separator) is accepted ONLY in strict 3-digit groups (١٬٥٠٠ -> 1500), the same rule as parseAmountInput,
// and otherwise refused («٢٬٥»); U+066B (Arabic decimal separator) and "." are the decimal point; more than one decimal point,
// exponents and any other stray character are refused; Arabic-Indic and Persian digits are accepted; surrounding spaces, NBSP and
// RLM/LRM are trimmed. Pure, no decimal.js.

/**
 * What a number field keeps while the person types: Arabic-Indic and Persian digits become Latin, U+066B becomes ".", the Arabic comma
 * becomes ","; nothing is dropped, so a problem can be shown instead of the number being reshaped ("1.5.2" stays "1.5.2").
 */
export function normalizeQuantity(text: string): string {
  return text
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0))
    .replace(/٫/g, ".")
    .replace(/،/g, ",");
}

export type QuantityProblem = "comma" | "grouping" | "format" | "decimals" | null;
export type ParsedQuantity = { ok: true; value: string } | { ok: false; problem: Exclude<QuantityProblem, null> };

// spaces, NBSP, narrow NBSP and the bidi marks (LRM, RLM, ALM) a phone keyboard or a paste brings around a number
const EDGE = /^[\s  ‎‏؜]+|[\s  ‎‏؜]+$/g;
const PLAIN = /^(\d+)(?:\.(\d*))?$|^\.(\d+)$/;
const GROUPED = /^[1-9]\d{0,2}(?:٬\d{3})+(?:\.\d*)?$/;

/**
 * Reads a typed quantity: `{ ok, value }` with a plain decimal ("1500", "0.5", "" for an empty field), or the problem the field shows.
 * `decimals` is how many decimal places the unit allows (0 for pieces); `signed` allows one leading minus (printer offsets).
 */
export function parseQuantity(text: string, opts: { decimals?: number; signed?: boolean } = {}): ParsedQuantity {
  let t = normalizeQuantity(text).replace(EDGE, "");
  if (t === "") return { ok: true, value: "" };
  if (t.includes(",")) return { ok: false, problem: "comma" };
  let sign = "";
  if (opts.signed && /^[-−]/.test(t)) { sign = "-"; t = t.slice(1); }
  if (t.includes("٬")) {
    if (!GROUPED.test(t)) return { ok: false, problem: /^[\d٬.]+$/.test(t) ? "grouping" : "format" };
    t = t.replace(/٬/g, "");
  }
  const m = PLAIN.exec(t);
  if (!m) return { ok: false, problem: "format" };
  const whole = m[1] ?? "0";
  const frac = m[2] ?? m[3] ?? "";
  if (opts.decimals !== undefined && frac.length > opts.decimals) return { ok: false, problem: "decimals" };
  return { ok: true, value: sign + whole + (frac ? "." + frac : "") };
}

/** What is wrong with a typed quantity (see parseQuantity), or null. */
export function quantityProblem(text: string, decimals?: number, signed?: boolean): QuantityProblem {
  const r = parseQuantity(text, { decimals, signed });
  return r.ok ? null : r.problem;
}
