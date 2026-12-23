// The credit limit a supplier gives (T009, 20270123000003): what is used of it is what we owe him, and what is left. A notice, never a refusal. Pure:
// amounts are decimal texts, compared as whole cents.
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";

export type SupplierCredit = { limit: string; used: string; left: string; over: boolean };

/** `owed`: the balance of the suppliers' aging (what we owe less our advances; below zero = nothing is used); `adding`: what a purchase would add to it. */
export function supplierCredit(limit: string | null | undefined, owed: string | number, adding: bigint = BigInt(0)): SupplierCredit | null {
  const max = limit === null || limit === undefined ? null : parseUnits(limit, 2);
  if (max === null) return null;
  const now = (parseUnits(String(owed), 2) ?? BigInt(0)) + adding;
  const used = now > BigInt(0) ? now : BigInt(0);
  return { limit: unitsToFixed(max, 2), used: unitsToFixed(used, 2), left: unitsToFixed(max > used ? max - used : BigInt(0), 2), over: used > max };
}
