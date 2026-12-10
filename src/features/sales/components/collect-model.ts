import type { ActionResult } from "@/lib/actions/result";
import { parseAmountInput } from "@/lib/money/parse";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import type { ArAgingItem, CashBoxRef, Currency } from "@/types/sales";

/** The boxes a customer's payment can go into: his own currency, or pounds (a dollar customer paying in pounds, S29). */
export const collectBoxes = (boxes: CashBoxRef[], currency: Currency) => boxes.filter((b) => b.currency === currency || b.currency === "SDG");

/** S29: the exact pound amount that settles a dollar customer's invoices (amount/not_fully_allocated {expected}), as typed text; else null. */
export function expectedAmount(res: ActionResult<unknown> | undefined): string | null {
  if (!res || res.ok || res.code !== "VALIDATION_FAILED") return null;
  const e = ((res.detail as { errors?: { field?: string; code?: string; expected?: unknown }[] } | undefined)?.errors ?? [])
    .find((x) => x.field === "amount" && x.code === "not_fully_allocated");
  const v = e?.expected;
  return typeof v === "number" || (typeof v === "string" && /^\d+(\.\d+)?$/.test(v)) ? String(v) : null;
}

// ------------------------------------------------------------------ naming the debts a receipt settles (N6 contract; nav round N4a)

/** A debt's stable key on the screen (an invoice's id or a debit's journal line). */
export const debtKey = (d: Pick<ArAgingItem, "kind" | "invoice_id" | "debit_id">): string => (d.kind === "invoice" ? `i:${d.invoice_id}` : `d:${d.debit_id}`);

/** What a debt is called: an invoice, an opening balance line, a voucher (a refund or payment to him), or another earlier debt. */
export function debtKind(d: Pick<ArAgingItem, "kind" | "source_type">): "invoice" | "opening" | "voucher" | "other" {
  if (d.kind === "invoice") return "invoice";
  if (d.source_type === "customer_opening") return "opening";
  if (d.source_type === "voucher") return "voucher";
  return "other";
}

export type PickedDebt = { key: string; amount: string };
export type AllocationLine = { invoiceId: string; amount: string } | { debitId: string; amount: string };
export type AllocationPlan = {
  allocations: AllocationLine[];
  /** the keys in the order sent: a server error on allocation line n belongs to keys[n - 1] */
  keys: string[];
  /** decimal texts (4 places) */
  assigned: string; rest: string | null;
  /** per debt key: the line's amount is not a positive number, or is above what may still be allocated to it */
  problems: Record<string, "invalid" | "exceeds">;
  /** the receipt amount is missing, or smaller than what was assigned */
  amount: "missing" | "short" | null;
};

const U = 4;
const units = (v: string | number | null | undefined) => (v === null || v === undefined ? null : parseUnits(parseAmountInput(String(v)) ?? "x", U));

/**
 * The named allocations of a receipt and how they reconcile with its amount: assigned + rest («على الحساب») = the amount, always, before
 * anything is posted. The rest is applied by the server to the oldest debt first (O39).
 */
export function allocationPlan(items: ArAgingItem[], picked: PickedDebt[], amountText: string): AllocationPlan {
  const problems: AllocationPlan["problems"] = {};
  const allocations: AllocationLine[] = [];
  const keys: string[] = [];
  let sum = BigInt(0);
  for (const p of picked) {
    const item = items.find((d) => debtKey(d) === p.key);
    if (!item) continue;
    const u = units(p.amount);
    if (u === null || u <= BigInt(0)) { problems[p.key] = "invalid"; continue; }
    const max = units(item.open);
    if (max !== null && u > max) problems[p.key] = "exceeds";
    sum += u;
    const amount = unitsToFixed(u, U).replace(/\.?0+$/, "");
    allocations.push(item.kind === "invoice" ? { invoiceId: item.invoice_id as string, amount } : { debitId: item.debit_id as string, amount });
    keys.push(p.key);
  }
  const total = amountText.trim() === "" ? null : units(amountText);
  const amount = total === null || total <= BigInt(0) ? "missing" : sum > total ? "short" : null;
  return { allocations, keys, problems, amount, assigned: unitsToFixed(sum, U), rest: total === null || amount === "short" ? null : unitsToFixed(total - sum, U) };
}

/** The amount a ticked debt starts with: what is still owed on it, within what may be allocated to it. */
export function startAmount(d: Pick<ArAgingItem, "owed" | "open">): string {
  const owed = units(d.owed) ?? BigInt(0);
  const open = units(d.open) ?? owed;
  return unitsToFixed(owed < open ? owed : open, U).replace(/\.?0+$/, "");
}
