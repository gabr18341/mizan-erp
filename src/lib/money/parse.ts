// Parsing what a person typed into a plain decimal string. Kept apart from the money index so browser code can use it
// without pulling decimal.js into the bundle.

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
