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

export { parseAmountInput } from "./parse";
