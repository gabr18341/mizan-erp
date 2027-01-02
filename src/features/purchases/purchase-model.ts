// The purchase screens' arithmetic (T005 Task 11), pure and browser-safe: BigInt units, no decimal.js, no float. The server computes and
// stores every figure; these functions only PREVIEW what it will compute (the same rounding: half-up, ties away from zero), turn the
// percent a person types into the fraction the RPC stores, and plan a supplier payment the way the RPC would.
import { parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";
import { parseAmountInput } from "@/lib/money/parse";
import type { ReceiptState, ReceivedBatch } from "@/types/purchases";

const ZERO = BigInt(0);
const ONE = BigInt(1);
const TEN = BigInt(10);
const HUNDRED = BigInt(100);
const pow10 = (n: number) => TEN ** BigInt(n);

/**
 * A number as a person typed it, normalised ONCE (fix round 1, I-2): Arabic-Indic and Persian digits, the Arabic separators and 3-digit
 * grouping become plain ASCII ("٢٬٦٥٠" -> "2650", "1,500.5" -> "1500.5"), as the sale form does (parseAmountInput). Empty stays "". Text
 * that is not a number is returned trimmed as it is, so every later check refuses it (never silently dropped).
 */
export function typed(text: string | null | undefined): string {
  const t = (text ?? "").trim();
  if (t === "") return "";
  return parseAmountInput(t) ?? t;
}

/** A typed field that holds something that is not a number (an empty field is not "bad": it is absent). */
export const badNumber = (text: string | null | undefined): boolean => (text ?? "").trim() !== "" && parseAmountInput((text ?? "").trim()) === null;

/** Text of a non-negative decimal with at most `scale` decimals (typed digits normalised first); null otherwise. */
function strictUnits(text: string, scale: number): bigint | null {
  const t = typed(text);
  if (!new RegExp(`^\\d+(\\.\\d{1,${scale}})?$`).test(t)) return null;
  return parseUnits(t, scale);
}

/** A fixed text without trailing zeros ("12.500000" -> "12.5", "3.000" -> "3"). */
export function trimZeros(fixed: string): string {
  return fixed.includes(".") ? fixed.replace(/0+$/, "").replace(/\.$/, "") : fixed;
}

// ------------------------------------------------------------------ the line discount: percent on screen, fraction in the database

/**
 * The percent a person types ("12.5") as the fraction purchase_invoice_save_draft takes ("0.125"): 0 <= percent < 100, at most 4 decimals
 * (the column is numeric(9, 6): a fraction with 6 decimals). "" = no discount ("0"). null = not a valid percent.
 */
export function percentToFraction(text: string): string | null {
  const t = text.trim();
  if (t === "") return "0";
  const p = strictUnits(t, 4); // units of 10^-4 percent = units of 10^-6 fraction
  if (p === null || p >= HUNDRED * pow10(4)) return null;
  return trimZeros(unitsToFixed(p, 6));
}

/** The stored fraction ("0.125000") as the percent shown ("12.5"); "" for none. Exact: a 6-decimal fraction is a 4-decimal percent. */
export function fractionToPercent(fraction: string | number | null | undefined): string {
  if (fraction === null || fraction === undefined) return "";
  const f = parseUnits(String(fraction), 6);
  if (f === null || f === ZERO) return "";
  return trimZeros(unitsToFixed(f, 4));
}

// ------------------------------------------------------------------ line amounts (the server's formula, decision D of 20270120000004)

export type LineTax = { rate: string; inclusive: boolean } | null;
export type LineAmounts = { gross: bigint; discount: bigint; net: bigint; tax: bigint; total: bigint };

/**
 * One purchase line in cents of the document currency: gross = round(qty x unit_cost, 2), discount = round(gross x fraction, 2),
 * then the tax of private.compute_tax on gross - discount (an inclusive tax is taken out of it). null when a figure is not a number.
 */
export function lineAmounts(qty: string, unitCost: string, fraction: string, tax: LineTax): LineAmounts | null {
  const q = parseUnits(typed(qty) || "x", 6);
  const c = parseUnits(typed(unitCost) || "x", 4);
  const f = parseUnits(typed(fraction) || "0", 6);
  if (q === null || c === null || f === null || q < ZERO || c < ZERO) return null;
  const gross = roundDiv(q * c, pow10(8));
  const discount = roundDiv(gross * f, pow10(6));
  const after = gross - discount;
  if (!tax) return { gross, discount, net: after, tax: ZERO, total: after };
  const rate = parseUnits(tax.rate, 4);
  if (rate === null) return null;
  if (tax.inclusive) {
    const net = roundDiv(after * HUNDRED * pow10(4), HUNDRED * pow10(4) + rate);
    return { gross, discount, net, tax: after - net, total: after };
  }
  const t = roundDiv(after * rate, HUNDRED * pow10(4));
  return { gross, discount, net: after, tax: t, total: after + t };
}

/** The sum of lines' amounts (lines that are not numbers yet count as nothing). */
export function sumLines(lines: (LineAmounts | null)[]): LineAmounts {
  const out = { gross: ZERO, discount: ZERO, net: ZERO, tax: ZERO, total: ZERO };
  for (const l of lines) {
    if (!l) continue;
    out.gross += l.gross; out.discount += l.discount; out.net += l.net; out.tax += l.tax; out.total += l.total;
  }
  return out;
}

export const centsText = (u: bigint) => unitsToFixed(u, 2);

// ------------------------------------------------------------------ conversion to pounds

/** round(amount x rate, 2): a document amount in its currency at a rate (the server's round_money). null when either is not a number. */
export function toBase(amountCents: bigint, rate: string): bigint | null {
  const r = parseUnits(typed(rate) || "x", 6);
  if (r === null) return null;
  return roundDiv(amountCents * r, pow10(6));
}

// ------------------------------------------------------------------ the extra costs (q2): allocated by line value, largest remainder

/**
 * The extra costs `total` (cents, SDG) shared over the lines by their value in SDG (cents), the server's rule (decision F, fix round 1):
 * each share E x value / sum rounded DOWN to the cent, then the cents left one each to the largest fractional parts (ties: the earlier
 * line). The shares add up to `total` exactly and none is negative. With no value at all nothing is allocated (all zeros).
 */
export function allocateByValue(values: bigint[], total: bigint): bigint[] {
  const sum = values.reduce((a, v) => a + (v > ZERO ? v : ZERO), ZERO);
  if (sum === ZERO || total <= ZERO) return values.map(() => ZERO);
  const parts = values.map((v, i) => {
    const num = total * (v > ZERO ? v : ZERO);
    return { i, floor: num / sum, rem: num % sum };
  });
  let left = total - parts.reduce((a, p) => a + p.floor, ZERO);
  const order = [...parts].sort((a, b) => (a.rem === b.rem ? a.i - b.i : a.rem > b.rem ? -1 : 1));
  const out = parts.map((p) => p.floor);
  for (const p of order) {
    if (left <= ZERO) break;
    out[p.i] += ONE;
    left -= ONE;
  }
  return out;
}

/**
 * The cost per base unit the invoice will post a line at (decision F), as a preview: net in the line's currency x rate (SDG), plus its
 * share of the extra costs, over the base quantity; 6 decimals (the engine's unit cost). null without a positive base quantity.
 */
export function unitCostBase(netCents: bigint, rate: string, extraCents: bigint, baseQty: string): string | null {
  const base = parseUnits(typed(baseQty) || "x", 6);
  const sdg = toBase(netCents, rate);
  if (base === null || base <= ZERO || sdg === null) return null;
  // (cents x 10^4) / (base x 10^-6) = units of 10^-6 per base unit
  return unitsToFixed(roundDiv((sdg + extraCents) * pow10(10), base), 6);
}

// ------------------------------------------------------------------ a purchase return line: the netted amount (decision D2 of 20270120000005)

/**
 * What a return line is worth. A line taken after a price credit note keeps the ORIGINAL unit cost while its gross is netted, so
 * qty x unit_cost overstates it: the screen shows the line's stored line_total. `netted` says the two differ (the note explains why).
 */
export function returnLineShown(l: { qty: number | string; unit_cost: number | string; line_total: number | string; tax_amount?: number | string }): { amount: string; netted: boolean } {
  const amount = parseUnits(String(l.line_total), 2) ?? ZERO;
  const tax = parseUnits(String(l.tax_amount ?? 0), 2) ?? ZERO;
  const naive = roundDiv((parseUnits(String(l.qty), 6) ?? ZERO) * (parseUnits(String(l.unit_cost), 4) ?? ZERO), pow10(8));
  // an exclusive tax is on top of the gross; an inclusive one is inside it: either way gross <= naive when nothing was netted
  const netted = amount - tax < naive && amount < naive;
  return { amount: centsText(amount), netted };
}

/** What an invoice line may still give back, in its own unit: received - returned before (base quantity / factor), 6 decimals, never below 0. */
export function returnableQty(l: { id: string; qty: number; factor: number }, returnedBase: Record<string, number>): number {
  const back = (returnedBase[l.id] ?? 0) / (l.factor || 1);
  return Math.max(0, Number((l.qty - back).toFixed(6)));
}

// ------------------------------------------------------------------ the warehouse of a line (T013)

type Received = { warehouseId: string; warehouseName: string; lines: { warehouseId: string; warehouseName: string }[] };
/** Some of its goods did not go into the invoice's own warehouse: every line then says where it went. */
export const warehousesDiffer = (inv: Received): boolean => inv.lines.some((l) => l.warehouseId !== inv.warehouseId);
/** The warehouses its goods went into, each once, in the order of the lines. */
export const warehouseNames = (inv: Received): string[] =>
  inv.lines.length === 0 ? [inv.warehouseName] : [...new Map(inv.lines.map((l) => [l.warehouseId, l.warehouseName])).values()];

/**
 * The warehouse a person chose on a line of the form, while the invoice is in `branchId`; undefined = the invoice's. The choice is never forgotten: it does not hold
 * while the invoice is in another branch (the form says so) and holds again when it comes back. One stopped since is still named, so the form asks for another.
 */
export function lineWarehouse(line: { warehouseId?: string }, warehouses: { id: string; branchId: string }[], branchId: string | null): string | undefined {
  const w = warehouses.find((x) => x.id === line.warehouseId);
  return w && branchId && w.branchId !== branchId ? undefined : line.warehouseId;
}

/** The warehouses an invoice's goods can go back from, a return for each: first those with something left. */
export function returnWarehouses(inv: { lines: (Received["lines"][number] & { id: string; qty: number; factor: number })[]; returnedBase: Record<string, number> }): { id: string; name: string }[] {
  const all = [...new Map(inv.lines.map((l) => [l.warehouseId, l.warehouseName]))].map(([id, name]) => ({ id, name, left: inv.lines.some((l) => l.warehouseId === id && returnableQty(l, inv.returnedBase) > 0) }));
  return [...all.filter((w) => w.left), ...all.filter((w) => !w.left)].map(({ id, name }) => ({ id, name }));
}

/** T013: a row of the return of a purchase received by notes: one batch of one invoice line. */
export const batchRow = (lineId: string, batchId: string | null) => (batchId ? `${lineId}:${batchId}` : lineId);
/** What a row of the return form sends: the invoice's line and, when it has one, the batch. */
export const returnedLine = (rowId: string): { originalLineId: string; batchId?: string } => {
  const [originalLineId, batchId] = rowId.split(":");
  return { originalLineId, ...(batchId ? { batchId } : {}) };
};
/**
 * A purchase received by notes as the return form reads it: a row for each batch that arrived of a line, with what arrived of it as its quantity. What did not arrive is
 * on no row: it is closed with a claim, not returned.
 */
export function arrivedForReturn<L extends { id: string; qty: number; factor: number; batchNo: string | null }>(inv: { lines: L[] }, batches: ReceivedBatch[]): { lines: L[]; returnedBase: Record<string, number> } {
  const lines = inv.lines.flatMap((l) => batches.filter((b) => b.lineId === l.id).map((b) => ({ ...l, id: batchRow(l.id, b.batchId), qty: Number((b.received / (l.factor || 1)).toFixed(6)), batchNo: b.batchNo })));
  return { lines, returnedBase: Object.fromEntries(batches.map((b) => [batchRow(b.lineId, b.batchId), b.returned])) };
}

// ------------------------------------------------------------------ a supplier payment's plan (decision D of 20270120000006)

/** One debt of report_ap_aging {supplier_id} items: an invoice or a credit line (an opening balance). */
export type ApItem = {
  kind: "invoice" | "credit"; invoice_id: string | null; credit_id: string | null; number: string | null; supplier_invoice_no?: string | null;
  source_type?: string | null; reference?: string | null; currency: "SDG" | "USD"; doc_date: string;
  /** the day a payment on account orders by (the server's own order) */
  due_date: string | null;
  /** T009: the day it is due by, when that is the supplier's invoice date and nothing is stored: shown, never ordered by */
  effective_due_date?: string | null; owed: number | string; open: number | string;
};
export type Allocation = { documentType: "purchase_invoice" | "supplier_credit"; documentId: string; amount: string };

export const apItemKey = (d: ApItem) => (d.kind === "invoice" ? `i:${d.invoice_id}` : `c:${d.credit_id}`);

/** What a payment may still allocate to a debt: what it still owes now (`owed`, after debits on account), never above its `open`. */
export function apItemCap(d: ApItem): bigint {
  const owed = parseUnits(String(d.owed), 2) ?? ZERO;
  const open = parseUnits(String(d.open), 2) ?? ZERO;
  return owed < open ? owed : open;
}

/** `?debt=<uuid>`: the debt a payment was asked for from its own page («سدّد المورد» of an invoice or of a bill), by the id the payment names it with. */
export const DEBT_PARAM = "debt";
/** That debt as the payment form starts on it, with the whole cents it owes, when it is among the open debts the form holds; else null and the form starts as it always did. */
export function askedDebt(items: ApItem[] | null | undefined, id: string | undefined): { key: string; amount: string } | null {
  const d = id ? items?.find((x) => (x.kind === "invoice" ? x.invoice_id : x.credit_id) === id) : undefined;
  if (!d) return null;
  // whole cents, never above what is owed: the cap is rounded, and a dollar debt paid in pounds may keep a fraction of a cent (99.9999)
  const whole = [d.owed, d.open].map((v) => (parseUnits(String(v), 6) ?? ZERO) / pow10(4)).reduce((a, b) => (a < b ? a : b));
  return whole > ZERO ? { key: apItemKey(d), amount: centsText(whole) } : null;
}

/** The oldest debt first, as the server orders them: due date (none last), date, a credit line before an invoice, then the id. Before the id the server asks who was posted
 *  first, which this list does not carry: the number (none last) stands for it. One text a debt, compared by code point (collate "C"). */
const place = (d: ApItem) => `${d.due_date ?? "\uffff"}${d.doc_date}${d.kind}${d.number ?? "\uffff"}\0${apItemKey(d)}`;
export function oldestFirst(items: ApItem[]): ApItem[] {
  return [...items].sort((a, b) => (place(a) < place(b) ? -1 : 1));
}

/**
 * The payment spread over the debts, oldest first, up to each one's cap: amount + discount (a discount is allocated with the money,
 * decision C). Used when a discount is given (the automatic plan of the server leaves a credit line on account, so a discount against an
 * opening balance would be refused discount_earned/exceeds_allocated: the plan names it explicitly, carry 6) and as the starting point
 * of a hand-made split. null when the amount or the discount is not an amount to the cent.
 */
export function autoAllocations(items: ApItem[], amount: string, discount = ""): { allocations: Allocation[]; rest: string } | null {
  const a = amount.trim() === "" ? ZERO : strictUnits(amount, 2);
  const d = discount.trim() === "" ? ZERO : strictUnits(discount, 2);
  if (a === null || d === null) return null;
  let left = a + d;
  const out: Allocation[] = [];
  for (const it of oldestFirst(items)) {
    if (left <= ZERO) break;
    const cap = apItemCap(it);
    if (cap <= ZERO) continue;
    const take = cap < left ? cap : left;
    out.push({ documentType: it.kind === "invoice" ? "purchase_invoice" : "supplier_credit", documentId: (it.kind === "invoice" ? it.invoice_id : it.credit_id) ?? "", amount: centsText(take) });
    left -= take;
  }
  return { allocations: out, rest: centsText(left) };
}

export type PlanCheck = {
  /** the sum of the named amounts */
  assigned: string;
  /** what goes on the supplier's account (amount + discount - assigned); null when that is negative (more named than paid) */
  rest: string | null;
  /** per debt key: the amount is not an amount, or above what it may take */
  problems: Record<string, "invalid" | "exceeds">;
  /** the discount is not covered by the named amounts (exceeds_allocated) */
  discountUncovered: boolean;
};

/** The person's own split checked as the server will: each amount to the cent and within the debt's cap; the discount fully allocated. */
export function checkPlan(items: ApItem[], picked: { key: string; amount: string }[], amount: string, discount = ""): PlanCheck {
  const byKey = new Map(items.map((i) => [apItemKey(i), i]));
  const problems: PlanCheck["problems"] = {};
  let assigned = ZERO;
  for (const p of picked) {
    const it = byKey.get(p.key);
    const v = strictUnits(p.amount, 2);
    if (!it || v === null || v <= ZERO) { problems[p.key] = "invalid"; continue; }
    if (v > apItemCap(it)) problems[p.key] = "exceeds";
    assigned += v;
  }
  const a = strictUnits(amount, 2) ?? ZERO;
  const d = discount.trim() === "" ? ZERO : strictUnits(discount, 2) ?? ZERO;
  const rest = a + d - assigned;
  return { assigned: centsText(assigned), rest: rest < ZERO ? null : centsText(rest), problems, discountUncovered: d > ZERO && assigned < d };
}

// ------------------------------------------------------------------ a sale price in pounds (the quick price edit, fix round 1 I-3)

/**
 * What a typed sale price is in pounds at today's rate: a USD-priced item's price x rate, to the cent; an SDG price as it is; null when the
 * price is not a number or a USD price has no rate. The edit itself is stored in the item's own currency.
 */
export function priceInPounds(price: string, currency: "SDG" | "USD", rate: string | null): string | null {
  const p = parseUnits(typed(price) || "x", 4);
  if (p === null || p < ZERO) return null;
  if (currency === "SDG") return centsText(roundDiv(p, BigInt(100)));
  if (!rate) return null;
  const r = parseUnits(typed(rate) || "x", 6);
  return r === null ? null : centsText(roundDiv(p * r, pow10(8)));
}

// ------------------------------------------------------------------ the supplier's balance as text for WhatsApp (no public link)

/** The plain message of a supplier statement (owner rule: the statement goes as text, never as a public link). */
export function statementText(t: { title: string; balance: string; lines: string[] }): string {
  return [t.title, ...t.lines, t.balance].filter((s) => s.trim() !== "").join("\n");
}

// ------------------------------------------------------------------ the due date of a purchase invoice (M2, 20270121000002)

/** The longest due date the server takes: 3,650 days after the invoice date (the longest supplier terms). */
export const DUE_MAX_DAYS = 3650;

const DAY = /^(\d{4})-(\d{2})-(\d{2})$/;

/** A calendar day 'YYYY-MM-DD' + n days (n may be negative), computed on the calendar (UTC, no clock); null when it is not a real day. */
export function addDays(day: string, n: number): string | null {
  const m = DAY.exec(day);
  if (!m) return null;
  const d = new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3])));
  if (d.getUTCFullYear() !== Number(m[1]) || d.getUTCMonth() !== Number(m[2]) - 1 || d.getUTCDate() !== Number(m[3])) return null;
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}

/**
 * The automatic due date, the server's rule (decision A): the invoice date (today when the draft has none: it is posted that day) + the
 * supplier's payment terms. No terms: the invoice date, the day the aging counts such an invoice due (the post stores no due date for it,
 * as for a sales invoice). null when the date is not a day. T009: with a date on the supplier's own invoice the caller passes THAT date
 * here and to the functions below (dueFrom): the terms count from it; without terms it is due that day (nothing stored: 20270123000021 D, F).
 */
export function autoDueDate(invoiceDate: string, today: string, termsDays: number | null): string | null {
  return addDays(invoiceDate || today, termsDays ?? 0);
}

/** T009: the day an invoice's due date is counted from: the supplier's own invoice date when it is given, else the invoice date ("" = today). */
export const dueFrom = (supplierDate: string, invoiceDate: string): string => supplierDate || invoiceDate;

/**
 * The server's checks of the supplier's invoice date before anything is sent (20270123000021 B): not a day = "invalid"; after today = "future"; more than
 * 3,650 days before the invoice date (today without one) = "tooOld". After the invoice date is fine: his paper often comes later.
 */
export function supplierDateProblem(day: string, invoiceDate: string, today: string): "invalid" | "future" | "tooOld" | null {
  if (!day) return null;
  if (addDays(day, 0) === null) return "invalid";
  if (day > today) return "future";
  const oldest = addDays(invoiceDate || today, -DUE_MAX_DAYS);
  return oldest !== null && day < oldest ? "tooOld" : null;
}

/** The due date on the form: a day the person chose (`touched`), else automatic, following the invoice date and the supplier. */
export type DueDateState = { dueDate: string; touched: boolean };

/** What the form shows: the chosen day, else the automatic one. */
export function shownDueDate(s: DueDateState, invoiceDate: string, today: string, termsDays: number | null): string {
  return s.touched ? s.dueDate : autoDueDate(invoiceDate, today, termsDays) ?? "";
}

/**
 * An edit of the field is the person's own: a day is the chosen date; an empty value (an emptied field, or a day still being typed: the date
 * field reports "" until it is one) stays theirs, shown empty and sent as automatic (null). Only «تلقائي» (AUTO_DUE) gives the filled
 * automatic date back: an empty edit must not, or the field would refill under the person's fingers.
 */
export function editDueDate(value: string): DueDateState {
  return { dueDate: value.trim(), touched: true };
}

/** Automatic again: the field shows the date + the supplier's terms and follows them. */
export const AUTO_DUE: DueDateState = { dueDate: "", touched: false };

/** What the field is: automatic (filled from the date and terms), a chosen day, or emptied by the person (automatic when sent). */
export function dueDateMode(s: DueDateState): "auto" | "chosen" | "empty" {
  return !s.touched ? "auto" : s.dueDate ? "chosen" : "empty";
}

/** A saved draft's state: a stored date is one the person chose; null (automatic) follows the date and the supplier. */
export function dueDateFromDraft(stored: string | null | undefined): DueDateState {
  return stored ? { dueDate: stored, touched: true } : AUTO_DUE;
}

/** The due_date the form sends: the chosen day, else null (automatic: the post resolves it from the date and the supplier's terms). */
export function dueDatePayload(s: DueDateState): string | null {
  return s.touched && s.dueDate ? s.dueDate : null;
}

/**
 * Which hint the form's due date shows: the chosen date's, else the automatic one's by the supplier's terms. Only null (or unknown) terms
 * are "no terms"; 0 days are terms of their own (due on the invoice date), worded as such (review finding 3: `termsDays ? … :` read 0 as none).
 */
export function dueHint(mode: "auto" | "chosen" | "empty", termsDays: number | null | undefined): "chosen" | "days" | "zero" | "noTerms" {
  if (mode === "chosen") return "chosen";
  if (termsDays === null || termsDays === undefined) return "noTerms";
  return termsDays === 0 ? "zero" : "days";
}

/**
 * The due date a read-only screen shows (the invoice view, the list), and whether it is the automatic one:
 * - a stored date: that date (a draft's chosen date, a posted invoice's date);
 * - a DRAFT without one (automatic): the date the post will resolve and the server's effective_due_date reads, the invoice date (today
 *   without one) + the supplier's terms now (none: + 0 days), marked automatic;
 * - an invoice that was POSTED (or cancelled after its post) without one: postedDueDate, what the aging counts;
 * - a cancelled draft (never posted, no number): none.
 */
export function invoiceDueShown(
  inv: { status: "draft" | "posted" | "cancelled"; number: string | null; dueDate: string | null; invoiceDate: string | null; supplierInvoiceDate?: string | null; knownDueDate?: string | null },
  termsDays: number | null | undefined, today: string,
): { date: string | null; auto: boolean } {
  if (inv.dueDate) return { date: inv.dueDate, auto: false };
  if (inv.status === "draft") return { date: autoDueDate(inv.supplierInvoiceDate ?? inv.invoiceDate ?? "", today, termsDays ?? null), auto: true };
  return { date: postedDueDate(inv, termsDays), auto: false };
}

/**
 * The due date of an invoice that was posted (number set: posted, or cancelled after its post), as the aging and the reports count it
 * (private.supplier_open_items: coalesce(due_date, invoice_date + the supplier's CURRENT payment_terms_days), 20270121000002 D): the stored
 * date, else the supplier's own invoice date (T009: both are the server's known_due_date, one rule), else - an invoice of a supplier that had no terms at its post, which the post leaves without one (as sales invoices) - its invoice
 * date + the supplier's terms now, its invoice date itself while he has none. Never posted (no number): none.
 */
export function postedDueDate(
  inv: { number: string | null; dueDate: string | null; invoiceDate: string | null; knownDueDate?: string | null }, termsDays: number | null | undefined,
): string | null {
  if (inv.knownDueDate ?? inv.dueDate) return inv.knownDueDate ?? inv.dueDate;
  if (inv.number === null || !inv.invoiceDate) return null;
  return addDays(inv.invoiceDate, termsDays ?? 0);
}

/**
 * The server's checks of a chosen due date (purchase_invoice_save_draft, M2 B), before anything is sent: not a day = "invalid"; before the
 * invoice date (today without one) = "before"; more than 3,650 days after it = "tooFar". An automatic date, or an invoice date that is not a
 * day (it gets its own error), is not judged here.
 */
export function dueDateProblem(s: DueDateState, invoiceDate: string, today: string): "invalid" | "before" | "tooFar" | null {
  if (!s.touched || !s.dueDate) return null;
  if (addDays(s.dueDate, 0) === null) return "invalid";
  const from = invoiceDate || today;
  const max = addDays(from, DUE_MAX_DAYS);
  if (max === null) return null;
  if (s.dueDate < from) return "before";
  return s.dueDate > max ? "tooFar" : null;
}

/** T013: the word for how far a purchase received later has come. Nothing open: all of it, less than was invoiced, or nothing at all. */
export const receiptWord = (r: ReceiptState): "none" | "partial" | "done" | "short" | "closed" =>
  r.status !== "done" ? r.status : r.received === 0 ? "closed" : r.short > 0 ? "short" : "done";
