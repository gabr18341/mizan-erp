import { sumDecimal } from "@/lib/money/decimal-sum";
import { mulUnits, parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";
import { parseAmountInput } from "@/lib/money/parse";
import type { CashBoxRef, PaymentMethod } from "@/types/sales";

// The arithmetic of the sale form, pure (unit-tested against the figures of the pgTAP tests). It is the SERVER's arithmetic
// (private.sales_doc_lines + private.compute_tax, migration 20270112000002) so the total the form asks to be paid is the total the post
// checks the payments against (E4-C1): line gross = round(qty x price, 2); the invoice discount spread over the lines in cents by the
// largest remainder (ties: the earlier line); then the ITEM's tax on what is left (S22): exclusive tax = round(after x rate / 100, 2) on
// top, inclusive net = round(after / (1 + rate / 100), 2) and tax = after - net. Exact cents in BigInt, no floats and no decimal.js
// (the page's first load must stay under the 200 KB budget): amounts leave as fixed two-decimal text ("1050.00").
export type SaleLine = {
  key: string; itemId: string; itemUnitId: string; name: string; unitName: string; qty: string; price: string | null;
  /** the item's code (the lookup key when the price list changes) and the item's tax (null = no tax) */
  code?: string; taxId?: string | null;
  /** why there is no price: the list has none, or a dollar-priced item and no dollar rate today */
  priceIssue?: "noPrice" | "noRate" | "repriceFailed" | null;
  /** T009: the lowest sale price of the line's unit in the document's currency (absent: the item has none, or a line opened from a draft: the server knows) */
  min?: string | null;
  /** T009: the item's units, when it has several and was picked here: the line may change to another */
  units?: SaleUnit[];
  /** base units in one of the line's unit, and a service, which has no stock (T012: for what is available beside the quantity) */
  factor?: string; service?: boolean;
  /** T012: the warehouse this line is sold from; absent = the invoice's */
  warehouseId?: string;
};
export type SaleUnit = { itemUnitId: string; name: string; price: string | null; priceIssue: "noPrice" | "noRate" | null; min?: string | null; factor?: string };
export type SalePayment = { key: string; method: PaymentMethod; amount: string; auto: boolean; cashAccountId: string; reference: string; attachmentPath: string | null };
/** A tax as the form needs it: percent rate as text ("15", "12.5"), inclusive or not, active or stopped. */
export type TaxRef = { rate: string; inclusive: boolean; active: boolean };

const ZERO = BigInt(0);
const ONE = BigInt(1);
const HUNDRED = BigInt(100);
const RATE_SCALE = 4; // a tax rate has at most 4 decimals (numeric(7,4))
const RATE_ONE = BigInt(10) ** BigInt(RATE_SCALE);
/** A typed value as ASCII decimal text (Arabic digits and separators accepted), or null. */
const num = (s: string | null | undefined): string | null => parseAmountInput(s ?? "");

/** A line's gross in cents: round(qty x price, 2) like the server; null while qty or price is not a number. */
function lineCents(l: SaleLine): bigint | null {
  const q = num(l.qty);
  const p = num(l.price);
  return q !== null && p !== null ? mulUnits(q, p, 2) : null;
}

/** A line's gross (qty x price, before the invoice discount and tax), fixed text; null while qty or price is not a number. */
export function lineTotal(l: SaleLine): string | null {
  const c = lineCents(l);
  return c === null ? null : unitsToFixed(c, 2);
}

/** (net, tax) of an amount in cents at a percent rate: private.compute_tax. */
export function computeTax(afterCents: bigint, rate: string, inclusive: boolean): { net: bigint; tax: bigint } | null {
  const r = parseUnits(rate, RATE_SCALE);
  if (r === null || r < ZERO || r > HUNDRED * RATE_ONE) return null;
  if (inclusive) {
    const net = roundDiv(afterCents * HUNDRED * RATE_ONE, HUNDRED * RATE_ONE + r);
    return { net, tax: afterCents - net };
  }
  return { net: afterCents, tax: roundDiv(afterCents * r, HUNDRED * RATE_ONE) };
}

/** The invoice discount (cents) spread over the bases (cents) by the largest remainder, ties to the earlier line: the server's spread. */
export function spreadDiscount(discount: bigint, bases: bigint[]): bigint[] {
  const total = bases.reduce((s, b) => s + b, ZERO);
  if (discount <= ZERO || total <= ZERO) return bases.map(() => ZERO);
  const floors = bases.map((b) => (discount * b) / total);
  const rem = bases.map((b, i) => discount * b - floors[i] * total);
  let extra = discount - floors.reduce((s, f) => s + f, ZERO);
  const order = bases.map((_, i) => i).sort((a, b) => (rem[b] > rem[a] ? 1 : rem[b] < rem[a] ? -1 : a - b));
  const out = [...floors];
  for (const i of order) {
    if (extra <= ZERO) break;
    out[i] += ONE;
    extra -= ONE;
  }
  return out;
}

export type LineFigures = { gross: string; discount: string; net: string; tax: string; total: string };
export type SaleFigures = {
  lines: (LineFigures | null)[];
  subtotal: string; discountTotal: string; taxTotal: string; total: string;
  /** what keeps the form from knowing the server's total: per line (1-based) and for the invoice discount */
  problems: { line: Record<number, "noPrice" | "noRate" | "repriceFailed" | "qty" | "taxUnknown" | "taxInactive">; discount: "invalid" | "exceeds" | null };
};

/** The invoice discount as typed: up to 2 decimals, >= 0 (the server's rule); "" = none; null = not acceptable. */
export function discountCents(text: string): bigint | null {
  if (text.trim() === "") return ZERO;
  const v = num(text);
  if (v === null || v.startsWith("-") || (v.split(".")[1]?.length ?? 0) > 2) return null;
  return parseUnits(v, 2);
}

/**
 * The figures the server will compute for these lines, this invoice discount and these taxes. A line that cannot be computed (no price,
 * no rate, an unknown or stopped tax, a quantity that is not a number) is named in `problems` and left out of the total.
 */
export function saleFigures(lines: SaleLine[], opts: { discount?: string; taxes?: Record<string, TaxRef> } = {}): SaleFigures {
  const problems: SaleFigures["problems"] = { line: {}, discount: null };
  const gross = lines.map((l, i) => {
    if (l.priceIssue) problems.line[i + 1] = l.priceIssue;
    else if (l.price === null) problems.line[i + 1] = "noPrice";
    const c = lineCents(l);
    if (c === null && !problems.line[i + 1]) problems.line[i + 1] = "qty";
    return c;
  });
  const bases = gross.map((g) => g ?? ZERO);
  const subtotal = bases.reduce((s, b) => s + b, ZERO);
  let disc = discountCents(opts.discount ?? "");
  if (disc === null) {
    problems.discount = "invalid";
    disc = ZERO;
  } else if (disc > subtotal) {
    problems.discount = "exceeds";
    disc = ZERO;
  }
  const shares = spreadDiscount(disc, bases);
  let tax = ZERO;
  let total = ZERO;
  const out = lines.map((l, i) => {
    if (gross[i] === null) return null;
    const after = bases[i] - shares[i];
    let parts: { net: bigint; tax: bigint } | null = { net: after, tax: ZERO };
    if (l.taxId) {
      const t = opts.taxes?.[l.taxId];
      if (!t) problems.line[i + 1] ??= "taxUnknown";
      else if (!t.active) problems.line[i + 1] ??= "taxInactive";
      parts = t ? computeTax(after, t.rate, t.inclusive) : null;
    }
    if (!parts) return null;
    tax += parts.tax;
    total += parts.net + parts.tax;
    return { gross: unitsToFixed(bases[i], 2), discount: unitsToFixed(shares[i], 2), net: unitsToFixed(parts.net, 2), tax: unitsToFixed(parts.tax, 2), total: unitsToFixed(parts.net + parts.tax, 2) };
  });
  return { lines: out, subtotal: unitsToFixed(subtotal, 2), discountTotal: unitsToFixed(disc, 2), taxTotal: unitsToFixed(tax, 2), total: unitsToFixed(total, 2), problems };
}

/** The total of the lines (with their taxes and the invoice discount when given): what the payments must cover. */
export function saleTotal(lines: SaleLine[], opts: { discount?: string; taxes?: Record<string, TaxRef> } = {}): string {
  return saleFigures(lines, opts).total;
}

/**
 * The price of a unit from item_lookup (asked with the customer's price list): the lookup already applies the server's rule (a dollar
 * item = round_to_step(price x today's rate, step), a pound item = round(price, 2)), the same the save applies to an invoice of today.
 * No price in the list = noPrice; a dollar price and no rate = noRate (the server could not price it either).
 */
export function unitPrice(price: { amount: string | null; currency: "SDG" | "USD"; native?: string } | null, invoice: InvoicePricing = SDG_PRICING): { price: string | null; priceIssue: "noPrice" | "noRate" | null } {
  if (!price) return { price: null, priceIssue: "noPrice" };
  if (invoice.currency === "USD") {
    // a dollar invoice (a dollar customer, nav round N1): the server's list price (private.sales_doc_lines) is the dollar price as it is,
    // and a pound price converted round(price / rate, 2) at the rate in force (today's for a sale of today)
    if (price.native === undefined) return { price: null, priceIssue: "noPrice" };
    if (price.currency === "USD") return { price: price.native, priceIssue: null };
    const n = parseUnits(price.native, 12);
    const r = invoice.rate === null ? null : parseUnits(invoice.rate, 12);
    if (n === null) return { price: null, priceIssue: "noPrice" };
    if (r === null || r <= ZERO) return { price: null, priceIssue: "noRate" };
    return { price: unitsToFixed(roundDiv(n * HUNDRED, r), 2), priceIssue: null };
  }
  if (price.amount === null) return { price: null, priceIssue: price.currency === "USD" ? "noRate" : "noPrice" };
  return { price: price.amount, priceIssue: null };
}

/** The invoice's currency (the customer's, decision D of migration 20270112000002) and the dollar rate in force (null = none). */
export type InvoicePricing = { currency: "SDG" | "USD"; rate: string | null };
const SDG_PRICING: InvoicePricing = { currency: "SDG", rate: null };

/** The price list the server prices a customer's invoice from (S21): his own list while it is active, else the company's default list. */
export function customerListId(customerListId: string | null | undefined, lists: { id: string; isDefault: boolean; isActive: boolean }[]): string | null {
  const own = customerListId ? lists.find((l) => l.id === customerListId && l.isActive) : undefined;
  return own?.id ?? lists.find((l) => l.isDefault)?.id ?? null;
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

/** The dollar rate (pounds per dollar) the post will use for a sale of today, and the company's price rounding step (null = to the cent). */
export type UsdTender = { rate: string; step: string | null };

/** private.round_to_step on exact units: the nearest multiple of |step|, half-up; no step (or 0) = to the cent. */
function roundToStep(units: bigint, step: string | null): bigint {
  const s = step === null ? null : parseUnits(step, EXACT);
  if (s === null || s === ZERO) return roundDiv(units, TO_EXACT) * TO_EXACT;
  const abs = s < ZERO ? -s : s;
  return roundDiv(units, abs) * abs;
}

export type PaymentPlan = {
  /** what each payment sends: pounds, except a cash_usd payment, which sends the DOLLARS handed over */
  amounts: string[];
  /** still to pay in pounds (negative = the pound payments exceed the total; "0.00" = covered) */
  left: string;
  /** the pounds given back out of the branch's pound box (a dollar tender above what it covers), fixed text */
  change: string;
  /** the dollars' worth in pounds, round(USD x rate, 2), when there is a dollar payment */
  usdValue: string | null;
  /** what the server would refuse: no rate, a second dollar row, dollars not needed, change as large as the tender, change beside credit */
  problem: null | "noRate" | "duplicateUsd" | "notNeeded" | "overtender" | "changeWithCredit";
};

/**
 * The payments as the server judges them (private.sales_invoice_post_core, decision E of migration 20270112000002): the pound methods
 * never exceed the total; a cash_usd payment is DOLLARS, worth T = round(USD x rate, 2), it covers what the others leave (R) and the change
 * round_to_step(T - R, step) leaves the pound box; refused when R <= 0 (the dollars are not needed), when the change reaches T, or beside a
 * credit portion. An `auto` payment (never a dollar one) takes what the others and the dollars leave, never below zero.
 */
export function paymentPlan(payments: SalePayment[], total: string, usd: UsdTender | null = null): PaymentPlan {
  const totalU = (parseUnits(total, 2) ?? ZERO) * TO_EXACT;
  const dollars = payments.filter((p) => p.method === "cash_usd");
  let problem: PaymentPlan["problem"] = dollars.length > 1 ? "duplicateUsd" : null;
  const usdText = dollars[0] ? num(dollars[0].amount) : null;
  let t: bigint | null = null;
  if (dollars.length > 0) {
    if (!usd) problem ??= "noRate";
    else if (usdText !== null) t = (mulUnits(usdText, usd.rate, 2) ?? ZERO) * TO_EXACT;
  }
  const isAuto = (p: SalePayment) => p.auto && p.method !== "cash_usd";
  const fixed = payments.reduce((s, p) => (isAuto(p) || p.method === "cash_usd" ? s : s + (payUnits(p.amount) ?? ZERO)), ZERO);
  const autoLeft = totalU - fixed - (t ?? ZERO);
  const auto = autoLeft > ZERO ? autoLeft : ZERO;
  const amounts = payments.map((p) => (isAuto(p) ? fixedExact(auto) : num(p.amount) ?? p.amount));
  const others = fixed + (payments.some(isAuto) ? auto : ZERO);
  let left = totalU - others;
  let change = ZERO;
  if (dollars.length > 0 && t !== null && t > ZERO) {
    const r = totalU - others;
    if (others > totalU) left = r;
    else if (r <= ZERO) { left = ZERO; problem ??= "notNeeded"; }
    else if (t < r) left = r - t;
    else {
      left = ZERO;
      change = roundToStep(t - r, usd?.step ?? null);
      if (change >= t) problem ??= "overtender";
      else if (change > ZERO && payments.some((p, i) => p.method === "credit" && (payUnits(amounts[i]) ?? ZERO) > ZERO)) problem ??= "changeWithCredit";
    }
  }
  return { amounts, left: fixedExact(left), change: fixedExact(change), usdValue: t === null ? null : fixedExact(t), problem };
}

/** The amount of each payment (see paymentPlan). */
export function paymentAmounts(payments: SalePayment[], total: string, usd: UsdTender | null = null): string[] {
  return paymentPlan(payments, total, usd).amounts;
}

/** What is still to pay after the payments, as fixed text (negative = more than the total; "0.00" = paid in full). */
export function remaining(payments: SalePayment[], total: string, usd: UsdTender | null = null): string {
  return paymentPlan(payments, total, usd).left;
}

/** True when a fixed amount from this model is zero ("0.00"). */
export const isZeroAmount = (fixed: string): boolean => parseUnits(fixed, EXACT) === ZERO;

/**
 * The boxes a method can use in a branch: cash = a cash box, bank = a bank, both in the invoice's currency (SDG, or USD for a dollar
 * customer: payment currency = invoice currency = box currency, decision E); cash_usd = a USD cash box (SDG invoices only); credit none.
 */
export function boxesFor(method: PaymentMethod, boxes: CashBoxRef[], branchId: string | null, invoiceCurrency: "SDG" | "USD" = "SDG"): CashBoxRef[] {
  if (method === "credit") return [];
  const kind = method === "bank" ? "bank" : "cash";
  const currency = method === "cash_usd" ? "USD" : invoiceCurrency;
  return boxes.filter((b) => b.kind === kind && b.currency === currency && b.branchId === branchId);
}

/** The payments after the invoice moved to another branch: each takes the first box of its method there (a box of the old branch is refused). */
export function rebox(payments: SalePayment[], boxes: CashBoxRef[], branchId: string | null, invoiceCurrency: "SDG" | "USD" = "SDG"): SalePayment[] {
  return payments.map((p) => (boxesFor(p.method, boxes, branchId, invoiceCurrency).some((b) => b.id === p.cashAccountId) ? p
    : { ...p, cashAccountId: boxesFor(p.method, boxes, branchId, invoiceCurrency)[0]?.id ?? "" }));
}

/** Adds an item, or one more of it when the same unit is already on the invoice from its own warehouse (a second scan). A line given another warehouse is
 *  left as it is (T012): picking the item again sells it from the invoice's warehouse too. */
export function addLine(lines: SaleLine[], line: Omit<SaleLine, "key" | "qty">, key: string): SaleLine[] {
  const same = lines.find((l) => l.itemId === line.itemId && l.itemUnitId === line.itemUnitId && !l.warehouseId);
  if (same) return lines.map((l) => (l === same ? { ...l, qty: sumDecimal([num(l.qty) ?? "0", "1"], 12) ?? "1" } : l));
  return [...lines, { ...line, key, qty: "1" }];
}

/**
 * The lines after the server said a price is not the list price (unit_price/not_list_price {list_price}, 1-based line): each such line
 * takes the server's list price (null = the list has none). Returns the new lines and how many prices changed, so the form can say so
 * and let the user confirm the new total before sending again.
 */
export function applyListPrices(lines: SaleLine[], errors: { field?: string; code?: string; line?: number; list_price?: number | string | null }[]): { lines: SaleLine[]; changed: number } {
  let changed = 0;
  const next = lines.map((l, i) => {
    const e = errors.find((x) => x.field === "unit_price" && x.code === "not_list_price" && x.line === i + 1);
    if (!e) return l;
    changed += 1;
    return e.list_price === null || e.list_price === undefined
      ? { ...l, price: null, priceIssue: "noPrice" as const }
      : { ...l, price: String(e.list_price), priceIssue: null };
  });
  return { lines: next, changed };
}

/**
 * What a credit refusal offers (CREDIT_LIMIT_EXCEEDED {limit, balance, new_amount, overdue}, decision G; nav round N1, review I1):
 * - collect: «حصّل من العميل» only when he owes something (balance > 0) or is overdue: the collect form lists debtors only, so for a
 *   customer who owes nothing it would be a dead end;
 * - alone: this sale's credit by itself is above the limit (he owes nothing and is not overdue): collecting cannot help, only paying
 *   part now, a higher limit or an approval;
 * - room: what the limit still allows on credit, limit - max(balance, 0), cut down to the cent, never negative (null = no limit).
 */
export function creditRefusal(d: { limit?: number | string | null; balance?: number | string | null; overdue?: boolean | null }): { collect: boolean; alone: boolean; room: string | null } {
  const bal = parseUnits(String(d.balance ?? 0), EXACT) ?? ZERO;
  const overdue = d.overdue === true;
  const collect = bal > ZERO || overdue;
  if (d.limit === null || d.limit === undefined) return { collect, alone: false, room: null };
  const lim = parseUnits(String(d.limit), EXACT) ?? ZERO;
  const left = lim - (bal > ZERO ? bal : ZERO);
  const room = left > ZERO ? (left / TO_EXACT) : ZERO;
  return { collect, alone: !collect, room: unitsToFixed(room, 2) };
}

/**
 * «ادفع الباقي الآن» is offered when cutting the credit to what the limit leaves would pass: this sale alone is over the limit, or he owes
 * but room remains (nav N1 re-review N3); never for an overdue refusal (no credit passes until he pays the overdue invoices).
 */
export function payPartHelps(r: ReturnType<typeof creditRefusal>, overdue: boolean): boolean {
  if (overdue || r.room === null) return false;
  return r.alone || (parseUnits(r.room, 2) ?? ZERO) > ZERO;
}

/**
 * «ادفع الباقي الآن»: the credit payment is cut to `room` (removed when the limit leaves nothing) and a pound or invoice-currency cash
 * payment takes the rest (the existing automatic payment, else a new one from `makeCash`). The user checks the amounts and confirms.
 */
export function payPartNow(payments: SalePayment[], room: string, makeCash: () => SalePayment): SalePayment[] {
  const at = payments.findIndex((p) => p.method === "credit");
  if (at < 0) return payments;
  const keep = (parseUnits(room, 2) ?? ZERO) > ZERO;
  const next = payments.flatMap((p, i) => (i !== at ? [p] : keep ? [{ ...p, amount: room, auto: false }] : []));
  return next.some((p) => p.auto && p.method !== "cash_usd" && p.method !== "credit") ? next : [...next, makeCash()];
}
