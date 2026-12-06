import { formatMoneyText } from "@/lib/money/decimal-text";
import type { Currency } from "@/types/sales";

/** JSON numbers of numeric columns, formatted through their string form (no float arithmetic, no decimal.js in the browser). */
export const money = (v: number | string | null | undefined, currency: Currency = "SDG") => formatMoneyText(String(v ?? 0), currency, { audience: "merchant" });

/** A quantity without trailing zeros, grouped. */
export function qty(v: number | string): string {
  const [int, frac = ""] = String(v).split(".");
  const f = frac.replace(/0+$/, "");
  return int.replace(/\B(?=(\d{3})+(?!\d))/g, ",") + (f ? `.${f}` : "");
}

/** dd/mm/yyyy from an ISO date or timestamp. */
export function day(v: string | null | undefined): string {
  if (!v) return "";
  const [y, m, d] = v.slice(0, 10).split("-");
  return `${d}/${m}/${y}`;
}
