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
  /** the keys in the order sent: a server error on allocation line n belongs to keys[n - 1] (see lineErrorKey) */
  keys: string[];
  /** decimal texts, to the cent */
  assigned: string; rest: string | null;
  /** per debt key: the amount is not a positive number with at most 2 decimals, or is above what is still owed on it (and may be allocated) */
  problems: Record<string, "invalid" | "exceeds">;
  /** the receipt amount is missing, not an amount to the cent, or smaller than what was assigned */
  amount: "missing" | "invalid" | "short" | null;
};

/**
 * Receipts, allocation lines and opening amounts are to the cent in SDG and in USD (N6 ruling; the server refuses more: amount/invalid,
 * allocations/invalid {line}). Every figure of the plan is in cents, so what is shown always adds up exactly.
 */
export const CENTS = 2;
/** The cents of a typed amount; null when it is not a number or has more than 2 decimals (never rounded: the server would refuse it). */
export function cents(v: string | number | null | undefined): bigint | null {
  if (v === null || v === undefined) return null;
  const text = parseAmountInput(String(v));
  if (text === null || (text.split(".")[1]?.length ?? 0) > CENTS) return null;
  return parseUnits(text, CENTS);
}
/** A figure the server sent (an owed or open amount, numeric(…, 4)) in cents, rounded down: never offer more than is there. */
const serverCents = (v: number | string | null | undefined): bigint | null => {
  if (v === null || v === undefined) return null;
  const u = parseUnits(String(v), 4);
  return u === null ? null : u / BigInt(100);
};
const plain = (u: bigint) => unitsToFixed(u, CENTS).replace(/\.?0+$/, "");

/** The most a debt may be given: what is still owed on it, within what the server lets a receipt allocate to it (N6: open). */
export function debtCap(d: Pick<ArAgingItem, "owed" | "open">): bigint {
  const owed = serverCents(d.owed) ?? BigInt(0);
  const open = serverCents(d.open) ?? owed;
  return owed < open ? owed : open;
}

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
    const u = cents(p.amount);
    if (u === null || u <= BigInt(0)) { problems[p.key] = "invalid"; continue; }
    if (u > debtCap(item)) problems[p.key] = "exceeds";
    sum += u;
    const amount = plain(u);
    allocations.push(item.kind === "invoice" ? { invoiceId: item.invoice_id as string, amount } : { debitId: item.debit_id as string, amount });
    keys.push(p.key);
  }
  const typed = amountText.trim();
  const total = typed === "" ? null : cents(typed);
  const amount = typed === "" ? "missing" : total === null || total <= BigInt(0) ? "invalid" : sum > total ? "short" : null;
  return { allocations, keys, problems, amount, assigned: unitsToFixed(sum, CENTS), rest: total === null || amount !== null ? null : unitsToFixed(total - sum, CENTS) };
}

/** The amount a ticked debt starts with: what is still owed on it, within what may be allocated to it (to the cent). */
export function startAmount(d: Pick<ArAgingItem, "owed" | "open">): string {
  return plain(debtCap(d));
}

/**
 * The debt a server refusal of allocation line n (1-based, the order sent) is about: the n-th key sent. The same order for
 * customer_receipt_post (every sent line is numbered) and allocate_settlement (its list is the sent order: any earlier error raises first).
 */
export function lineErrorKey(sentKeys: readonly string[], line: number): string | undefined {
  return Number.isInteger(line) && line >= 1 ? sentKeys[line - 1] : undefined;
}

/** The server's line errors by debt key (what the screen shows under each debt). */
export function lineErrorsByKey(sentKeys: readonly string[], lines: Record<number, string>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [n, text] of Object.entries(lines)) {
    const key = lineErrorKey(sentKeys, Number(n));
    if (key) out[key] = out[key] ? `${out[key]} · ${text}` : text;
  }
  return out;
}
