// Scale (weighing) barcode: EAN-13 = prefix(2) | item code(N) | value(10 - N) | check(1) (TRD 04 §8).
// The same cases (scale-vectors.json) drive public.scale_barcode_parse; keep the two in step.
// Everything is string arithmetic: the item code is never turned into a number, and the value keeps its decimals.

export type ScaleConfig = {
  prefixes: string[];
  itemCodeLength: number;
  valueKind: "weight" | "price";
  decimals: number;
};

export type ScaleBarcode = { scaleCode: string; kind: "weight" | "price"; value: string };

// weight: the value is grams, shown as kilograms (3 decimals); price: two decimals
export const DEFAULT_SCALE_CONFIG: ScaleConfig = {
  prefixes: ["20", "21", "22", "23", "24", "25", "26", "27", "28", "29"],
  itemCodeLength: 5,
  valueKind: "weight",
  decimals: 3,
};

const EAN13 = /^[0-9]{13}$/;
const PREFIX = /^[0-9]{2}$/;

function checkDigit(first12: string): number {
  let sum = 0;
  for (let i = 0; i < 12; i++) sum += Number(first12[i]) * (i % 2 === 0 ? 1 : 3);
  return (10 - (sum % 10)) % 10;
}

// null when the code is not a well-formed scale label of this configuration: not 13 ASCII digits, a wrong check digit,
// a prefix that is not configured, or an unusable configuration (item code length 1-9, decimals 0..value length).
// The caller must then treat the scan as a plain barcode, never as an item.
export function parseScaleBarcode(code: string, cfg: ScaleConfig): ScaleBarcode | null {
  const n = cfg.itemCodeLength;
  const valueLength = 10 - n;
  if (!Number.isInteger(n) || n < 1 || n > 9) return null;
  if (cfg.valueKind !== "weight" && cfg.valueKind !== "price") return null;
  if (!Number.isInteger(cfg.decimals) || cfg.decimals < 0 || cfg.decimals > valueLength) return null;
  if (!Array.isArray(cfg.prefixes) || cfg.prefixes.length === 0 || !cfg.prefixes.every((p) => typeof p === "string" && PREFIX.test(p))) {
    return null;
  }
  if (typeof code !== "string" || !EAN13.test(code)) return null;
  if (!cfg.prefixes.includes(code.slice(0, 2))) return null;
  if (checkDigit(code.slice(0, 12)) !== Number(code[12])) return null;

  // canonical scale_code: digits only, leading zeros stripped ("00123" -> "123", all zeros -> "0")
  const scaleCode = code.slice(2, 2 + n).replace(/^0+/, "") || "0";
  const digits = code.slice(2 + n, 12);
  const split = valueLength - cfg.decimals;
  const whole = digits.slice(0, split).replace(/^0+/, "") || "0";
  const value = cfg.decimals === 0 ? whole : `${whole}.${digits.slice(split)}`;
  return { scaleCode, kind: cfg.valueKind, value };
}
