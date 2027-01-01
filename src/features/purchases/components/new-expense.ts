// The arithmetic and the request of «سجّل مصروفًا جديدًا» (T013 PR 4b). Pure; the server computes and stores every figure.
import { carryBranch } from "@/lib/branch/current-branch";
import { parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";
import type { NewExpenseAnswer } from "@/types/import-expense";
import { centsText, dueDatePayload, typed } from "../purchase-model";
import type { Fields, NewExpensePlace } from "./NewExpense";

const cents = (text: string): bigint | null => { const s = typed(text); return /^\d{1,12}(\.\d{1,2})?$/.test(s) ? parseUnits(s, 2) : null; };
/** The tax at the company's standard percent, to the cent; "" when either is missing. */
export function filledTax(amount: string, percent: string | null): string {
  const a = cents(amount), p = percent === null ? null : parseUnits(percent, 4);
  return a === null || p === null ? "" : unitsToFixed(roundDiv(a * p, BigInt(1_000_000)), 2);
}
/** An amount above zero and a tax above zero, in cents; null = not one. */
export function expenseSums(amount: string, tax: string): { amount: bigint | null; tax: bigint | null; amountText: string; taxText: string; total: string } {
  const zero = BigInt(0), a = cents(amount), x = cents(tax), ok = (v: bigint | null) => (v !== null && v > zero ? v : null);
  return { amount: ok(a), tax: ok(x), amountText: centsText(a ?? zero), taxText: centsText(x ?? zero), total: centsText((a ?? zero) + (x ?? zero)) };
}
/** The request itself: what the other payee's fields hold is not sent. */
export function expenseBody({ companyId, branchId, requestId, f, currency, tax }: NewExpensePlace & { requestId: string; f: Fields; currency: "SDG" | "USD"; /** "" = none */ tax: string }) {
  const bill = f.pay === "supplier", due = dueDatePayload(f.due);
  return {
    companyId, requestId, accountId: f.accountId, currency, amount: typed(f.amount),
    payee: bill ? { type: "supplier" as const, supplierId: f.supplierId, branchId } : { type: "cash" as const, cashAccountId: f.boxId },
    ...(bill && tax !== "" ? { taxAmount: typed(tax) } : {}), ...(currency === "USD" && f.rate.trim() ? { exchangeRate: typed(f.rate) } : {}), ...(f.date ? { date: f.date } : {}),
    ...(bill && f.reference.trim() ? { reference: f.reference.trim() } : {}), ...(bill && f.paperDate ? { documentDate: f.paperDate } : {}), ...(bill && due ? { dueDate: due } : {}),
    ...(f.description.trim() ? { description: f.description.trim() } : {}), ...(f.image ? { attachmentPath: f.image.path } : {}),
  };
}
const PLACES: Record<string, (r: NewExpenseAnswer) => string> = { voucher: (r) => `accounting/vouchers/${r.document.id}`, purchase_expense: (r) => `purchases/expenses/${r.document.id}` };
/** The document of an answer, for a note: its number and its page. */
export const docOf = (companyId: string, r: NewExpenseAnswer) => ({ id: r.document.id, label: r.document.number, href: carryBranch(`/${companyId}/${PLACES[r.document.type](r)}`, window.location.search) });
