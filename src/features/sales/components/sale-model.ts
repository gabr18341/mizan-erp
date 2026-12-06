import Decimal from "decimal.js";
import { parseAmountInput } from "@/lib/money";
import type { CashBoxRef, PaymentMethod } from "@/types/sales";

// The arithmetic of the sale form, pure (unit-tested). The server recomputes everything; this is what the cashier sees while typing.
export type SaleLine = { key: string; itemId: string; itemUnitId: string; name: string; unitName: string; qty: string; price: string | null };
export type SalePayment = { key: string; method: PaymentMethod; amount: string; auto: boolean; cashAccountId: string; reference: string; attachmentPath: string | null };

const num = (s: string | null | undefined): Decimal | null => {
  const v = parseAmountInput(s ?? "");
  return v === null ? null : new Decimal(v);
};

/** A line's total: round(qty x price, 2) like the server (no tax, no discount on this form); null while qty or price is not a number. */
export function lineTotal(l: SaleLine): Decimal | null {
  const q = num(l.qty);
  const p = num(l.price);
  return q && p ? q.mul(p).toDecimalPlaces(2, Decimal.ROUND_HALF_UP) : null;
}

export function saleTotal(lines: SaleLine[]): Decimal {
  return lines.reduce((s, l) => s.add(lineTotal(l) ?? 0), new Decimal(0));
}

/** The amount of each payment: an `auto` payment takes what the others leave (never below zero). */
export function paymentAmounts(payments: SalePayment[], total: Decimal): string[] {
  const fixed = payments.reduce((s, p) => (p.auto ? s : s.add(num(p.amount) ?? 0)), new Decimal(0));
  const rest = Decimal.max(total.sub(fixed), 0);
  return payments.map((p) => (p.auto ? rest.toFixed(2) : p.amount));
}

/** What is still to pay after the payments (negative = more than the total). */
export function remaining(payments: SalePayment[], total: Decimal): Decimal {
  return paymentAmounts(payments, total).reduce((r, a) => r.sub(num(a) ?? 0), total);
}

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
  if (same) return lines.map((l) => (l === same ? { ...l, qty: new Decimal(num(l.qty) ?? 0).add(1).toString() } : l));
  return [...lines, { ...line, key, qty: "1" }];
}
