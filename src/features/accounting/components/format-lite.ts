// Formatting used by the app shell (dollar rate widget) on every page: string-only, no decimal.js in the shared bundle.

/** A rate as stored ("2650.00000000") shown with grouping and only the decimals it needs ("2,650"). */
export function fmtRate(v: string): string {
  const [rawInt, rawFrac = ""] = v.trim().replace(/^\+/, "").split(".");
  const neg = rawInt.startsWith("-");
  const int = (neg ? rawInt.slice(1) : rawInt).replace(/^0+(?=\d)/, "") || "0";
  const frac = rawFrac.replace(/0+$/, "");
  return (neg ? "-" : "") + int.replace(/\B(?=(\d{3})+(?!\d))/g, ",") + (frac ? `.${frac}` : "");
}

export function fmtDateTime(v: string, locale: string): string {
  return new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", {
    day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit", timeZone: "Africa/Khartoum",
  }).format(new Date(v)).replace(/[\u200e\u200f\u061c]/g, "");
}

/**
 * "2026-11-30" as "30/11/2026" in both languages (Latin digits, no bidi marks: shown inside an LTR isolate).
 */
export function fmtDate(v: string): string {
  const [y, m, d] = v.slice(0, 10).split("-");
  return `${d}/${m}/${y}`;
}

/** Today in the company time zone (Africa/Khartoum), YYYY-MM-DD. String-only (no decimal.js), so client screens can use it freely. */
export function today(): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format(new Date());
}
