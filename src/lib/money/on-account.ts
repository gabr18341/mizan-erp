// What a customer receipt settled (nav round N4 item 3, N6 contract), pure: its named invoices and debts, and the part on account.
import { mulUnits, parseUnits, unitsToFixed } from "./decimal-text";
import type { Currency } from "@/types/sales";

type Settled = { currency: Currency; amount: string; ratePay: string; [more: string]: unknown };

/**
 * The part of the receipt that names no debt (the result's `unallocated`, private.customer_receipt_result): its amount minus the allocations
 * in its own currency and, for a pound receipt of a dollar customer (S29), the dollar allocations at the rate it paid them, to the cent. That
 * part is on the customer's account and pays his oldest debt first (O39): «سداد رصيد سابق / على الحساب». Null when it cannot be worked out.
 */
export function onAccountPart(r: { amount: string; currency: Currency; invoices: Settled[]; debits: Settled[] }): string | null {
  const scale = r.currency === "USD" ? 4 : 2;
  const total = parseUnits(r.amount, scale);
  if (total === null) return null;
  let same = BigInt(0);
  let usd = BigInt(0);
  let rate: string | null = null;
  for (const a of [...r.invoices, ...r.debits]) {
    if (a.currency === r.currency) {
      const u = parseUnits(a.amount, scale);
      if (u === null) return null;
      same += u;
    } else {
      const u = parseUnits(a.amount, 4);
      if (u === null) return null;
      usd += u;
      rate ??= a.ratePay;
    }
  }
  let converted = BigInt(0);
  if (usd > BigInt(0)) {
    const c = mulUnits(unitsToFixed(usd, 4), rate ?? "0", 2);
    if (c === null) return null;
    converted = c;
  }
  const rest = total - same - converted;
  return unitsToFixed(rest < BigInt(0) ? BigInt(0) : rest, scale);
}
