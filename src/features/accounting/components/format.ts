import Decimal from "decimal.js";
import { formatMoney, parseAmountInput } from "@/lib/money";
import type { Audience } from "@/lib/hooks/useAudience";

/**
 * The number part of formatMoney ("2,650" from "2,650 ج.س"), for <Amount> which shows the currency code itself.
 * Accepts decimal strings or the JSON numbers of the report RPCs (converted through their string form, no float math).
 */
export function fmt(v: string | number | null | undefined, audience: Audience = "accountant", currency: "SDG" | "USD" = "SDG"): string {
  const s = v === null || v === undefined || v === "" ? "0" : String(v);
  return formatMoney(s, currency, { audience }).split(" ")[0];
}

/** A rate as typed or stored ("2650.00000000") shown with grouping and only the decimals it needs ("2,650"). */
export function fmtRate(v: string): string {
  const d = new Decimal(v);
  const [int, frac] = d.toFixed().split(".");
  return int.replace(/\B(?=(\d{3})+(?!\d))/g, ",") + (frac ? `.${frac}` : "");
}

/** Sum of typed amounts (Arabic digits accepted); invalid or empty cells count as zero. */
export function sumTyped(values: (string | undefined)[]): Decimal {
  return values.reduce((acc, v) => {
    const p = v ? parseAmountInput(v) : null;
    return p === null ? acc : acc.plus(p);
  }, new Decimal(0));
}

/** "2026-11-30" (or an ISO instant) as a short local date. */
export function fmtDate(v: string, locale: string): string {
  const d = new Date(v.length === 10 ? `${v}T00:00:00` : v);
  return new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { day: "2-digit", month: "2-digit", year: "numeric" }).format(d);
}

export function fmtDateTime(v: string, locale: string): string {
  return new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", {
    day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit", timeZone: "Africa/Khartoum",
  }).format(new Date(v));
}

/** Today in the company time zone (Africa/Khartoum), YYYY-MM-DD. */
export function today(): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format(new Date());
}
