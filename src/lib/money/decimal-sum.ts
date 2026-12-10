// Float-free sums of decimal text for client totals (a grid's footer). BigInt micro-units, no decimal.js in the client bundle.

const PATTERN = /^(-?)(\d+)(?:\.(\d*))?$/;

/** Parses "12.5" to an integer count of 10^-scale units, or null when it is not a plain decimal or has more than `scale` decimals. */
function toUnits(text: string, scale: number): bigint | null {
  const t = text.trim();
  if (t === "") return BigInt(0);
  const m = PATTERN.exec(t);
  if (!m) return null;
  const frac = m[3] ?? "";
  if (frac.length > scale) return null;
  const units = BigInt(m[2] + frac.padEnd(scale, "0"));
  return m[1] === "-" ? -units : units;
}

/** The exact sum as text without trailing zeros ("0.3", "6", "-1"), or null if any value is not a number or is finer than `scale`. */
export function sumDecimal(values: readonly string[], scale = 6): string | null {
  let total = BigInt(0);
  for (const v of values) {
    const u = toUnits(v, scale);
    if (u === null) return null;
    total += u;
  }
  const neg = total < BigInt(0);
  const digits = (neg ? -total : total).toString().padStart(scale + 1, "0");
  const whole = digits.slice(0, digits.length - scale);
  const frac = digits.slice(digits.length - scale).replace(/0+$/, "");
  return (neg ? "-" : "") + whole + (frac ? "." + frac : "");
}

/** Compares two plain decimals exactly: -1, 0 or 1; null when either is not a number or is finer than `scale` (no float rounding). */
export function compareDecimal(a: string, b: string, scale = 6): -1 | 0 | 1 | null {
  const x = toUnits(a, scale);
  const y = toUnits(b, scale);
  if (x === null || y === null) return null;
  return x < y ? -1 : x > y ? 1 : 0;
}

