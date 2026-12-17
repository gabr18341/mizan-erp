// What the customer hands over at the till, and what it settles (feat/pos-cashier-ux, H4/H6): ONE set of rules for the pay dialog's
// live preview and for the sale itself. checkout (client-service) calls settlePayments; the dialog calls previewPayment, which builds
// the same payments and calls the same settlePayments with the same rate and rounding step. The screen and the posting cannot differ.
import Decimal from "decimal.js";
import { roundMoney, roundToStep } from "@/lib/money";
import { parseAmountInput } from "@/lib/money/parse";
import type { Dec, PosPayment } from "./types";

const AMOUNT = /^[0-9]{1,12}(\.[0-9]{1,2})?$/;
const ZERO = new Decimal(0);
const fix2 = (d: Decimal) => d.toFixed(2);

/**
 * Why a set of payments does not settle the sale. BANK_REF_REQUIRED is the till's own rule (owner decision 2026-12-17: a Bankak amount
 * always carries its operation number), no server code.
 */
export type SettleCode = "PAYMENT_INVALID" | "INVALID_AMOUNT" | "PAYMENT_SUM" | "RATE_MISSING" | "BANK_REF_REQUIRED";
export type Settled = { ok: true; change: Decimal; credit: Decimal } | { ok: false; code: SettleCode };

/**
 * The checkout's payment rules (TRD 04 §4): SDG cash may exceed the total (the change, never more than a cash payment); dollars cash
 * (one payment at most) is worth roundMoney(USD x rate) and its change in SDG is round_to_step(value - the rest), as the server computes
 * it at the rate sent as rate_used; no change on a sale that is partly on credit. `rate` = the rate the sale uses (null = none).
 */
export function settlePayments(total: Decimal.Value, payments: PosPayment[], rate: Decimal.Value | null, step: number | null): Settled {
  const due = new Decimal(total);
  if (payments.length === 0 || payments.length > 10) return { ok: false, code: "PAYMENT_INVALID" };
  for (const p of payments) {
    if (!AMOUNT.test(p.amount) || new Decimal(p.amount).lte(0)) return { ok: false, code: "INVALID_AMOUNT" };
    if ((p.method === "cash_usd") !== (p.currency === "USD")) return { ok: false, code: "PAYMENT_INVALID" };
  }
  if (payments.some((p) => p.method === "bank" && !p.reference?.trim())) return { ok: false, code: "BANK_REF_REQUIRED" };
  const usd = payments.filter((p) => p.method === "cash_usd");
  if (usd.length > 1) return { ok: false, code: "PAYMENT_INVALID" };
  const credit = payments.filter((p) => p.method === "credit").reduce((a, p) => a.plus(p.amount), ZERO);
  const others = payments.filter((p) => p.method !== "cash_usd").reduce((a, p) => a.plus(p.amount), ZERO);
  if (usd.length === 1) {
    if (rate === null) return { ok: false, code: "RATE_MISSING" };
    const rest = due.minus(others);
    const value = roundMoney(new Decimal(usd[0].amount).times(rate));
    if (others.gt(due) || rest.lte(0) || value.lt(rest)) return { ok: false, code: "PAYMENT_SUM" };
    const change = roundToStep(value.minus(rest), step);
    if (change.gte(value) || (change.gt(0) && credit.gt(0))) return { ok: false, code: "PAYMENT_SUM" };
    return { ok: true, change, credit };
  }
  if (others.lt(due)) return { ok: false, code: "PAYMENT_SUM" };
  const change = others.minus(due);
  if (change.gt(0) && (credit.gt(0) || !payments.some((p) => p.method === "cash" && new Decimal(p.amount).gt(change)))) {
    return { ok: false, code: "PAYMENT_SUM" };
  }
  return { ok: true, change, credit };
}

/** The pay dialog's fields as typed (Arabic digits and thousands separators accepted); credit = «آجل»: the rest on the customer. */
export type PayForm = { cash: string; bank: string; ref: string; usd: string; credit: boolean };
/** What the sale settles against: its total, the dollar rate checkout would use (null = none on the device) and the rounding step. */
export type PayContext = { total: Dec; rate: Dec | null; step: number | null };

export const EMPTY_FORM: PayForm = { cash: "", bank: "", ref: "", usd: "", credit: false };

/** A typed amount as an ASCII decimal, "" when empty, null when it is not an amount (or negative). */
export function typedAmount(raw: string): string | "" | null {
  if (raw.trim() === "") return "";
  const v = parseAmountInput(raw);
  return v === null || v.startsWith("-") ? null : v;
}

/** the SDG value of a dollar amount, as checkout counts it; null = no rate */
function usdValue(usd: string, rate: Dec | null): Decimal | null {
  return rate === null ? null : roundMoney(new Decimal(usd).times(rate));
}

/**
 * The payments the dialog sends: the typed amounts, then
 * - «آجل»: whatever the cash, Bankak and dollars do not cover, on the customer's account;
 * - Bankak (or a Bankak part) with the cash field left empty: the rest in cash, exactly (the customer pays the rest in notes);
 * - nothing typed at all: the exact total in cash (the quickest sale, F12 then Enter).
 * autoCash = the cash the dialog filled in by itself (shown as «المتبقي نقداً»).
 */
export function buildPayments(form: PayForm, ctx: PayContext): { ok: true; payments: PosPayment[]; autoCash: Dec | null } | { ok: false; code: "INVALID_AMOUNT" } {
  const cash = typedAmount(form.cash);
  const bank = typedAmount(form.bank);
  const usd = typedAmount(form.usd);
  if (cash === null || bank === null || usd === null) return { ok: false, code: "INVALID_AMOUNT" };
  const total = new Decimal(ctx.total);
  const payments: PosPayment[] = [];
  let autoCash: Dec | null = null;
  const ref = form.ref.trim();
  if (cash) payments.push({ method: "cash", amount: cash, currency: "SDG" });
  if (bank) payments.push({ method: "bank", amount: bank, currency: "SDG", ...(ref ? { reference: ref } : {}) });
  if (usd) payments.push({ method: "cash_usd", amount: usd, currency: "USD" });
  const sdg = new Decimal(cash || 0).plus(bank || 0);
  if (form.credit) {
    const value = usd ? usdValue(usd, ctx.rate) : ZERO;
    const rest = total.minus(sdg).minus(value ?? ZERO);
    if (rest.gt(0) && value !== null) payments.push({ method: "credit", amount: fix2(roundMoney(rest)), currency: "SDG" });
  } else if (!cash && !usd && bank && new Decimal(bank).lt(total)) {
    autoCash = fix2(roundMoney(total.minus(bank)));
    payments.unshift({ method: "cash", amount: autoCash, currency: "SDG" });
  }
  if (payments.length === 0) payments.push({ method: "cash", amount: fix2(roundMoney(total)), currency: "SDG" });
  return { ok: true, payments, autoCash };
}

/** What the pay dialog shows while the cashier types (all SDG amounts as 2-decimal strings). */
export type PaymentPreview = {
  /** the payments «أكمل البيع» would send; null = a field is not an amount */
  payments: PosPayment[] | null;
  /** the settled sale: no error, its change */
  ok: boolean;
  code: SettleCode | "INVALID_AMOUNT" | null;
  /** «رجّع للزبون» (0.00 when none) */
  change: Dec;
  /** still owed in SDG after what was handed over and the credit (0.00 when covered) */
  owed: Dec;
  /** the cash the dialog fills in by itself (Bankak part + the rest in cash) */
  autoCash: Dec | null;
  /** the credit on the customer's account, when «آجل» */
  credit: Dec | null;
  /** «1 $ = X ج.س» and the total in dollars (rounded up to the cent: what covers it); null = no rate on the device */
  rate: Dec | null;
  totalUsd: Dec | null;
};

/** The live preview: the same payments and the same settlePayments as the sale. */
export function previewPayment(form: PayForm, ctx: PayContext): PaymentPreview {
  const total = new Decimal(ctx.total);
  const rate = ctx.rate;
  const totalUsd = rate !== null && new Decimal(rate).gt(0) ? fix2(total.div(rate).toDecimalPlaces(2, Decimal.ROUND_UP)) : null;
  const base = { rate, totalUsd };
  const built = buildPayments(form, ctx);
  if (!built.ok) return { ...base, payments: null, ok: false, code: built.code, change: "0.00", owed: fix2(total), autoCash: null, credit: null };
  const settled = settlePayments(total, built.payments, rate, ctx.step);
  const credit = built.payments.filter((p) => p.method === "credit").reduce((a, p) => a.plus(p.amount), ZERO);
  // what was handed over, in SDG (dollars at the sale's rate), and what that leaves unpaid
  let given = ZERO;
  for (const p of built.payments) {
    if (p.method === "credit") continue;
    if (p.method === "cash_usd") given = given.plus(usdValue(p.amount, rate) ?? ZERO);
    else given = given.plus(p.amount);
  }
  const owed = Decimal.max(ZERO, total.minus(given).minus(credit));
  return {
    ...base,
    payments: built.payments,
    ok: settled.ok,
    code: settled.ok ? null : settled.code,
    change: settled.ok ? fix2(settled.change) : "0.00",
    owed: settled.ok ? "0.00" : fix2(owed),
    autoCash: built.autoCash,
    credit: credit.gt(0) ? fix2(credit) : null,
  };
}

/**
 * «بنكك» on the pay dialog: the Bankak amount becomes what the cash and the dollars typed so far leave unpaid (an empty string when they
 * cover it already). An amount field that is not a number counts as empty.
 */
export function bankFill(form: PayForm, ctx: PayContext): string {
  const cash = typedAmount(form.cash) || "0";
  const usd = typedAmount(form.usd) || "0";
  const value = usdValue(usd, ctx.rate) ?? ZERO;
  const rest = new Decimal(ctx.total).minus(cash).minus(value);
  return rest.gt(0) ? fix2(roundMoney(rest)) : "";
}
