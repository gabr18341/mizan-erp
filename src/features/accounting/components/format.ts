import { formatMoney } from "@/lib/money";
import type { Audience } from "@/lib/hooks/useAudience";

/**
 * The number part of formatMoney ("2,650" from "2,650 ج.س"), for <Amount> which shows the currency code itself.
 * Accepts decimal strings or the JSON numbers of the report RPCs (converted through their string form, no float math).
 */
export function fmt(v: string | number | null | undefined, audience: Audience = "accountant", currency: "SDG" | "USD" = "SDG"): string {
  const s = v === null || v === undefined || v === "" ? "0" : String(v);
  return formatMoney(s, currency, { audience }).split(" ")[0];
}

/** Today in the company time zone (Africa/Khartoum), YYYY-MM-DD. */
export function today(): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format(new Date());
}

export { fmtDate, fmtDateTime, fmtRate } from "./format-lite";
