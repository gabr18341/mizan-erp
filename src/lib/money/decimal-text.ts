// Exact rounding, products and display for client screens (the sale form), without decimal.js: BigInt units of 10^-scale.
// Apart from decimal-sum.ts so the line grids that only add up a column do not carry it.
// Same rule as lib/money's roundMoney and PostgreSQL round(numeric): half-up, ties away from zero.

const ZERO = BigInt(0);
const TEN = BigInt(10);
const pow10 = (n: number) => TEN ** BigInt(n);

/** Text ("12.5", "-3", "1e-7") to units of 10^-scale, rounded half-up; null when it is not a number. */
export function parseUnits(text: string, scale: number): bigint | null {
  const m = /^\s*(-?)(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?\s*$/.exec(text);
  if (!m || (m[2] === "" && !m[3])) return null;
  if (Math.abs(Number(m[4] ?? 0)) > 100) return null; // an exponent this large is not an amount (BigInt would throw RangeError on 1e999999999)
  const digits = (m[2] || "0") + (m[3] ?? "");
  const shift = scale - (m[3] ?? "").length + Number(m[4] ?? 0); // digits x 10^shift = units
  let u = BigInt(digits);
  if (shift >= 0) u *= pow10(shift);
  else u = roundDiv(u, pow10(-shift));
  return m[1] === "-" ? -u : u;
}

/** a / d rounded half-up (away from zero), d > 0. */
export function roundDiv(a: bigint, d: bigint): bigint {
  const neg = a < ZERO;
  const abs = neg ? -a : a;
  const q = abs / d + (((abs % d) * BigInt(2)) >= d ? BigInt(1) : ZERO);
  return neg ? -q : q;
}

/** Units of 10^-scale as fixed text with exactly `scale` decimals ("-0.50"); zero is never "-0". */
export function unitsToFixed(u: bigint, scale: number): string {
  const neg = u < ZERO;
  const digits = (neg ? -u : u).toString().padStart(scale + 1, "0");
  const whole = digits.slice(0, digits.length - scale);
  const frac = digits.slice(digits.length - scale);
  return (neg ? "-" : "") + whole + (scale > 0 ? `.${frac}` : "");
}

/** a x b rounded half-up to `out` decimals, in units of 10^-out; null when either is not a number. */
export function mulUnits(a: string, b: string, out = 2, scale = 12): bigint | null {
  const x = parseUnits(a, scale);
  const y = parseUnits(b, scale);
  if (x === null || y === null) return null;
  return roundDiv(x * y, pow10(2 * scale - out));
}

const SYMBOL = { SDG: "ج.س", USD: "$" } as const;

/** lib/money's formatMoney for text amounts, without decimal.js: "2,650 ج.س" (merchant SDG drops a zero fraction). */
export function formatMoneyText(v: string, currency: "SDG" | "USD", opts: { audience: "merchant" | "accountant" }): string {
  const cents = parseUnits(v, 2) ?? ZERO;
  const neg = cents < ZERO;
  const abs = neg ? -cents : cents;
  const dropZeroFraction = opts.audience === "merchant" && currency === "SDG" && abs % BigInt(100) === ZERO;
  const fixed = unitsToFixed(abs, 2);
  const [int, frac] = (dropZeroFraction ? fixed.slice(0, -3) : fixed).split(".");
  const body = int.replace(/\B(?=(\d{3})+(?!\d))/g, ",") + (frac === undefined ? "" : `.${frac}`);
  return `${neg ? "-" : ""}${body} ${SYMBOL[currency]}`;
}
