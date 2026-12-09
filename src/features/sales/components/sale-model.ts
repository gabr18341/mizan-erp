import { sumDecimal } from "@/lib/money/decimal-sum";
import { mulUnits, parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import { parseAmountInput } from "@/lib/money/parse";
import type { CashBoxRef, PaymentMethod } from "@/types/sales";

// The arithmetic of the sale form, pure (unit-tested). The server recomputes everything; this is what the cashier sees while typing.
// Exact cents in BigInt, no floats and no decimal.js (the page's first load must stay under the 200 KB budget): amounts
// leave as fixed two-decimal text ("1050.00").
export type SaleLine = { key: string; itemId: string; itemUnitId: string; name: string; unitName: string; qty: string; price: string | null };
export type SalePayment = { key: string; method: PaymentMethod; amount: string; auto: boolean; cashAccountId: string; reference: string; attachmentPath: string | null };

const ZERO = BigInt(0);
/** A typed value as ASCII decimal text (Arabic digits and separators accepted), or null. */
const num = (s: string | null | undefined): string | null => parseAmountInput(s ?? "");

/** A line's total in cents: round(qty x price, 2) like the server (no tax, no discount on this form); null while qty or price is not a number. */
function lineCents(l: SaleLine): bigint | null {
  const q = num(l.qty);
  const p = num(l.price);
  return q !== null && p !== null ? mulUnits(q, p, 2) : null;
}

export function lineTotal(l: SaleLine): string | null {
  const c = lineCents(l);
  return c === null ? null : unitsToFixed(c, 2);
}

function totalCents(lines: SaleLine[]): bigint {
  return lines.reduce((s, l) => s + (lineCents(l) ?? ZERO), ZERO);
}

export function saleTotal(lines: SaleLine[]): string {
  return unitsToFixed(totalCents(lines), 2);
}

// Payments are compared EXACTLY, at four decimals (what the invoice schema accepts), not rounded to cents: a payment typed as 99.995
// against a total of 100.00 leaves 0.0050 and the form says so, as the server's sum check will (E5-M1).
const EXACT = 4;
const payUnits = (s: string | null | undefined): bigint | null => {
  const v = num(s);
  return v === null ? null : parseUnits(v, EXACT);
};
const TO_EXACT = BigInt(100);
/** Fixed text of exact units: two decimals as always, four only when the amount really has them. */
const fixedExact = (u: bigint): string => {
  const f = unitsToFixed(u, EXACT);
  return f.endsWith("00") ? f.slice(0, -2) : f;
};

/** The amount of each payment: an `auto` payment takes what the others leave (never below zero). A typed amount leaves as ASCII text (Arabic digits normalised). */
export function paymentAmounts(payments: SalePayment[], total: string): string[] {
  const fixed = payments.reduce((s, p) => (p.auto ? s : s + (payUnits(p.amount) ?? ZERO)), ZERO);
  const left = (parseUnits(total, 2) ?? ZERO) * TO_EXACT - fixed;
  const rest = fixedExact(left > ZERO ? left : ZERO);
  return payments.map((p) => (p.auto ? rest : num(p.amount) ?? p.amount));
}

/** What is still to pay after the payments, as fixed text (negative = more than the total; "0.00" = paid in full). */
export function remaining(payments: SalePayment[], total: string): string {
  const paid = paymentAmounts(payments, total).reduce((s, a) => s + (payUnits(a) ?? ZERO), ZERO);
  return fixedExact((parseUnits(total, 2) ?? ZERO) * TO_EXACT - paid);
}

/** True when a fixed amount from this model is zero ("0.00"). */
export const isZeroAmount = (fixed: string): boolean => parseUnits(fixed, EXACT) === ZERO;

/** The boxes a method can use in a branch: cash = an SDG cash box, bank = an SDG bank, cash_usd = a USD cash box; credit none. */
export function boxesFor(method: PaymentMethod, boxes: CashBoxRef[], branchId: string | null): CashBoxRef[] {
  if (method === "credit") return [];
  const kind = method === "bank" ? "bank" : "cash";
  const currency = method === "cash_usd" ? "USD" : "SDG";
  return boxes.filter((b) => b.kind === kind && b.currency === currency && (!branchId || b.branchId === branchId));
}

/** Adds an item, or one more of it when the same unit is already on the invoice (a second scan). */
export function addLine(lines: SaleLine[], line: Omit<SaleLine, "key" | "qty">, key: string): SaleLine[] {
  const same = lines.find((l) => l.itemId === line.itemId && l.itemUnitId === line.itemUnitId);
  if (same) return lines.map((l) => (l === same ? { ...l, qty: sumDecimal([num(l.qty) ?? "0", "1"], 12) ?? "1" } : l));
  return [...lines, { ...line, key, qty: "1" }];
}
