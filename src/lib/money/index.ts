// Money rounding and formatting (T002 Task 3). Shared layer: imports nothing from features.
// Mirrors private.round_money / private.round_to_step in SQL; src/lib/money/vectors.json is the shared test data.
// Never uses binary floats: amounts travel as decimal strings and are computed with decimal.js.
import Decimal from "decimal.js";

export type Currency = "SDG" | "USD";
export type MoneyInput = Decimal | string;

// Half-up = ties go away from zero (also for negatives), the same as PostgreSQL round(numeric).
const HALF_UP = Decimal.ROUND_HALF_UP;

/** Rounds to `scale` decimals, half-up (2.005 -> 2.01, -2.005 -> -2.01). */
export function roundMoney(v: MoneyInput, scale = 2): Decimal {
  return new Decimal(v).toDecimalPlaces(scale, HALF_UP);
}

/**
 * Rounds to the nearest multiple of `step`, half-up (13249.5 step 50 -> 13250). A missing or zero step rounds
 * to 2 decimals like roundMoney; a negative step is used by its absolute value.
 */
export function roundToStep(v: MoneyInput, step?: MoneyInput | number | null): Decimal {
  if (step === null || step === undefined) return roundMoney(v);
  const s = new Decimal(step).abs();
  if (s.isZero()) return roundMoney(v);
  return new Decimal(v).div(s).toDecimalPlaces(0, HALF_UP).times(s);
}

const SYMBOL: Record<Currency, string> = { SDG: "ج.س", USD: "$" };

function group(intPart: string): string {
  return intPart.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
}

/**
 * Display string such as "2,650 ج.س". Merchant audience: no zero fraction for SDG (2650, not 2650.00);
 * accountants and USD always see two decimals (PRD 08 §3).
 */
export function formatMoney(
  v: MoneyInput,
  currency: Currency,
  opts: { audience: "merchant" | "accountant" },
): string {
  let d = roundMoney(v, 2);
  if (d.isZero()) d = new Decimal(0); // no "-0.00"
  const dropZeroFraction = opts.audience === "merchant" && currency === "SDG" && d.isInteger();
  const fixed = d.abs().toFixed(dropZeroFraction ? 0 : 2);
  const [int, frac] = fixed.split(".");
  const body = group(int) + (frac === undefined ? "" : `.${frac}`);
  return `${d.isNegative() ? "-" : ""}${body} ${SYMBOL[currency]}`;
}

const EASTERN_ARABIC_DIGITS = "٠١٢٣٤٥٦٧٨٩"; // U+0660-0669
const PERSIAN_DIGITS = "۰۱۲۳۴۵۶۷۸۹"; // U+06F0-06F9

/**
 * Parses what a user typed into a plain ASCII decimal string, or null when it is not a number.
 * Accepts Eastern Arabic digits, the Arabic thousands separator (U+066C), the Arabic decimal separator (U+066B),
 * "," as thousands separator and surrounding spaces. Digits are kept as typed (no rounding); "٢٬٦٥٠" -> "2650".
 */
export function parseAmountInput(s: string): string | null {
  if (typeof s !== "string") return null;
  const t = s.trim().replace(/[٠-٩۰-۹]/g, (c) => {
    const i = EASTERN_ARABIC_DIGITS.indexOf(c);
    return String(i >= 0 ? i : PERSIAN_DIGITS.indexOf(c));
  });
  // Thousands separators ("," or U+066C) are valid only as 3-digit groups in the integer part ("2,5" is not 25).
  // Without separators: plain digits with an optional decimal part (".", or U+066B).
  const plain = /^-?(\d+([.٫]\d+)?|[.٫]\d+)$/;
  const grouped = /^-?\d{1,3}([,٬]\d{3})+([.٫]\d+)?$/;
  if (!plain.test(t) && !grouped.test(t)) return null;
  // A grouped number never starts with a 0 group ("0,500" is someone's 0.5 with a decimal comma, not 500).
  if (grouped.test(t) && /^-?0/.test(t)) return null;
  return t.replace(/[٬,]/g, "").replace(/٫/g, ".");
}
