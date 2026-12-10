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

/**
 * The company's stored setting `scale_barcode` ({prefixes?, item_code_length?, value_kind?, decimals?}, snake_case, TRD 03) as a
 * ScaleConfig, with the defaults and the refusals of public.scale_barcode_parse: a key of the wrong type (or a fractional number)
 * makes the whole configuration unusable (null: no scan is read as a scale label, as on the server). decimals defaults to 3 for
 * weight and 2 for price. Anything else than an object = the defaults.
 */
export function scaleConfigFromSettings(raw: unknown): ScaleConfig | null {
  const cfg = raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {};
  const prefixes = "prefixes" in cfg ? cfg.prefixes : DEFAULT_SCALE_CONFIG.prefixes;
  if (!Array.isArray(prefixes) || prefixes.length === 0 || !prefixes.every((p) => typeof p === "string" && PREFIX.test(p))) return null;
  const whole = (v: unknown) => typeof v === "number" && Number.isInteger(v);
  let itemCodeLength = DEFAULT_SCALE_CONFIG.itemCodeLength;
  if ("item_code_length" in cfg) {
    if (!whole(cfg.item_code_length)) return null;
    itemCodeLength = cfg.item_code_length as number;
  }
  if (itemCodeLength < 1 || itemCodeLength > 9) return null;
  let valueKind: ScaleConfig["valueKind"] = "weight";
  if ("value_kind" in cfg) {
    if (cfg.value_kind !== "weight" && cfg.value_kind !== "price") return null;
    valueKind = cfg.value_kind;
  }
  let decimals = valueKind === "weight" ? 3 : 2;
  if ("decimals" in cfg) {
    if (!whole(cfg.decimals)) return null;
    decimals = cfg.decimals as number;
  }
  if (decimals < 0 || decimals > 10 - itemCodeLength) return null;
  return { prefixes: prefixes as string[], itemCodeLength, valueKind, decimals };
}
