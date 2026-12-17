// T005 Task 10c (owner decision 2026-12-17, option 2): plan change with proration and a company credit. The TS copy, in cents, of
// private.subscription_quote (migration 20270120000011, decisions I-K). Pure: the «الاشتراك» page shows the whole calculation with it
// BEFORE sending; the server computes it again at submit and at approval, and those figures are the ones that count. Both copies are
// tested against the same table (pgTAP sub_18, __tests__/proration.test.ts).

import type { Period } from "./price-model";

/** The company's current paid period (subscription_overview.current): the latest approved request, with its FROZEN period price. */
export type CurrentPeriod = {
  requestId: string;
  number: string;
  planCode: string;
  period: Period;
  extraBranches: number;
  extraUsers: number;
  periodPrice: number;
  currency: string;
  periodStart: string;
  periodEnd: string;
};

export type Terms = { planCode: string; extraBranches: number; extraUsers: number; period: Period; currency: string; periodPrice: number };

/** Why the server would refuse this change (VALIDATION_FAILED {field, code}). */
export type QuoteProblem = "renewal_queued" | "currency_mismatch" | "change_basis";

export type Quote = {
  mode: "renew" | "change";
  periodDays: number | null;
  remainingDays: number | null;
  currentValue: number | null;
  newValue: number | null;
  difference: number | null;
  periodPrice: number;
  grossDue: number;
  creditBalance: number;
  creditUsed: number;
  creditEarned: number;
  amountDue: number;
  problem: QuoteProblem | null;
};

const DAY = 86_400_000;
const toCents = (n: number) => Math.round(n * 100);

/**
 * round(price x remaining / days, 2), half-up, on integer cents: floor((2·p·R + D) / (2·D)). Exact for any price under 10^9 and
 * D <= 366 (the products stay far below 2^53).
 */
export function prorateCents(priceCents: number, remaining: number, days: number): number {
  const n = 2 * priceCents * remaining + days;
  const d = 2 * days;
  return (n - (n % d)) / d;
}

/** D = whole days of the period (rounded), R = days left counting today, at most D (a period not started yet: R = D). */
export function periodDays(current: Pick<CurrentPeriod, "periodStart" | "periodEnd">, now: number): { days: number; remaining: number } {
  const start = Date.parse(current.periodStart);
  const end = Date.parse(current.periodEnd);
  const days = Math.max(1, Math.round((end - start) / DAY));
  const remaining = Math.min(days, Math.max(0, Math.ceil((end - Math.max(now, start)) / DAY)));
  return { days, remaining };
}

/**
 * (fix round 1, I1) When a later period is already paid (renewal_queued), the server's `current` IS that queued period (the latest
 * approved request): a change becomes possible when it STARTS, i.e. once it is the only period running. Its end is a period too far.
 */
export const changeOpensOn = (current: Pick<CurrentPeriod, "periodStart">): string => current.periodStart;

/** Same plan and add-ons as the current period: a renewal (the period, month or year, may differ). */
export const sameTerms = (c: CurrentPeriod, t: Pick<Terms, "planCode" | "extraBranches" | "extraUsers">) =>
  c.planCode === t.planCode && c.extraBranches === t.extraBranches && c.extraUsers === t.extraUsers;

/**
 * The quote of a request: renew (full period price) unless the company has a current paid period and asks for other terms (change:
 * the prorated difference, a credit when it is negative); then the credit of the plan's currency is used, never below 0.
 */
export function quoteOf(input: { current: CurrentPeriod | null; queued: boolean; terms: Terms; creditBalance: number; now?: number }): Quote {
  const { current, queued, terms } = input;
  const now = input.now ?? Date.now();
  const price = toCents(terms.periodPrice);
  const balance = Math.max(0, toCents(input.creditBalance));
  let mode: Quote["mode"] = "renew";
  let gross = price;
  let earned = 0;
  let dd: number | null = null, rr: number | null = null, cur: number | null = null, nw: number | null = null, diff: number | null = null;
  let problem: QuoteProblem | null = null;
  if (current && !sameTerms(current, terms)) {
    mode = "change";
    problem = queued ? "renewal_queued" : current.currency !== terms.currency ? "currency_mismatch" : current.period !== terms.period ? "change_basis" : null;
    const { days, remaining } = periodDays(current, now);
    dd = days; rr = remaining;
    cur = prorateCents(toCents(current.periodPrice), remaining, days);
    nw = prorateCents(price, remaining, days);
    diff = nw - cur;
    gross = Math.max(0, diff);
    earned = Math.max(0, -diff);
  }
  const used = Math.min(balance, gross);
  const c = (v: number | null) => (v === null ? null : v / 100);
  return {
    mode, periodDays: dd, remainingDays: rr, currentValue: c(cur), newValue: c(nw), difference: c(diff), periodPrice: price / 100,
    grossDue: gross / 100, creditBalance: balance / 100, creditUsed: used / 100, creditEarned: earned / 100, amountDue: (gross - used) / 100,
    problem,
  };
}

/** The server's quote jsonb (submit, approval, or what approving now would compute) in the page's shape; null when absent. */
export function quoteFromJson(v: unknown): Quote | null {
  if (!v || typeof v !== "object") return null;
  const q = v as Record<string, unknown>;
  if (q.mode !== "renew" && q.mode !== "change") return null;
  const num = (x: unknown) => Number(x ?? 0);
  const opt = (x: unknown) => (x == null ? null : Number(x));
  return {
    mode: q.mode, periodDays: opt(q.period_days), remainingDays: opt(q.remaining_days), currentValue: opt(q.current_value),
    newValue: opt(q.new_value), difference: opt(q.difference), periodPrice: num(q.period_price), grossDue: num(q.gross_due),
    creditBalance: num(q.credit_balance), creditUsed: num(q.credit_used), creditEarned: num(q.credit_earned), amountDue: num(q.amount_due),
    problem: null,
  };
}
