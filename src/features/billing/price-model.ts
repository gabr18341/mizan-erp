// Subscription prices and states (migration 20270120000011, decisions B and D). Pure: the subscription page, the app shell banner and the
// tests read it. The server computes the price again and freezes it on the request; this copy only shows it before sending.

export type Period = "month" | "year";

export type PlanPrice = {
  code: string;
  name: string;
  nameEn: string | null;
  maxBranches: number;
  maxUsers: number | null;
  maxTerminals: number | null;
  priceMonthly: number;
  priceYearly: number | null;
  extraBranchMonthly: number | null;
  extraUserMonthly: number | null;
  currency: string;
};

export type Price = {
  months: number;
  base: number;
  addOns: number;
  total: number;
  maxBranches: number;
  maxUsers: number | null;
  maxTerminals: number | null;
};

const cents = (n: number) => Math.round(n * 100);

/** Which add-ons the plan prices (a plan with unlimited users never sells extra users). */
export function addOnsOffered(plan: PlanPrice): { branches: boolean; users: boolean } {
  return { branches: plan.extraBranchMonthly !== null, users: plan.extraUserMonthly !== null && plan.maxUsers !== null };
}

/**
 * base = monthly | yearly (12 x monthly when unset); add-ons = (branches x branch price + users x user price) x months; in cents, so the
 * figure is the server's round(…, 2). An add-on the plan does not offer counts as none (the server refuses it: not_offered).
 */
export function priceOf(plan: PlanPrice, period: Period, extraBranches: number, extraUsers: number): Price {
  const months = period === "year" ? 12 : 1;
  const offered = addOnsOffered(plan);
  const eb = offered.branches ? Math.max(0, Math.trunc(extraBranches)) : 0;
  const eu = offered.users ? Math.max(0, Math.trunc(extraUsers)) : 0;
  const base = period === "year" ? cents(plan.priceYearly ?? plan.priceMonthly * 12) : cents(plan.priceMonthly);
  const addOns = (eb * cents(plan.extraBranchMonthly ?? 0) + eu * cents(plan.extraUserMonthly ?? 0)) * months;
  return {
    months,
    base: base / 100,
    addOns: addOns / 100,
    total: (base + addOns) / 100,
    maxBranches: plan.maxBranches + eb,
    maxUsers: plan.maxUsers === null ? null : plan.maxUsers + eu,
    maxTerminals: plan.maxTerminals === null ? null : plan.maxTerminals + eb,
  };
}

/** The code the owner writes on the transfer (subscription_overview: 'MZ-' + the first 8 hex digits of the company id). */
export function referenceCode(companyId: string): string {
  return `MZ-${companyId.replace(/-/g, "").slice(0, 8).toUpperCase()}`;
}

export type SubState = "trial" | "active" | "grace" | "read_only" | "suspended";
export type Subscription = { state: SubState; daysLeft: number; endsAt: string };

const DAY = 86_400_000;
const GRACE_DAYS = 3;

/**
 * Where the company stands (private.company_write_allowed: writing stops 3 days after the end). daysLeft: to the end (trial, active), to the
 * end of the grace (grace), negative days since the grace ended (read_only).
 */
export function subscriptionState(
  c: { status: string; trialEndsAt: string; subscriptionEndsAt: string | null },
  now: number = Date.now(),
): Subscription {
  const endsAt = c.status === "trial" ? c.trialEndsAt : c.subscriptionEndsAt ?? c.trialEndsAt;
  const end = Date.parse(endsAt);
  const days = (t: number) => Math.ceil((t - now) / DAY);
  if (c.status === "suspended") return { state: "suspended", daysLeft: days(end), endsAt };
  if (c.status === "read_only") return { state: "read_only", daysLeft: days(end + GRACE_DAYS * DAY), endsAt };
  if (now < end) return { state: c.status === "trial" ? "trial" : "active", daysLeft: days(end), endsAt };
  if (now < end + GRACE_DAYS * DAY) return { state: "grace", daysLeft: days(end + GRACE_DAYS * DAY), endsAt };
  return { state: "read_only", daysLeft: days(end + GRACE_DAYS * DAY), endsAt };
}

export type RenewalBanner = { key: "trialEnding" | "ending" | "grace" | "readOnly" | "suspended"; tone: "warn" | "error" };

/** The renewal banner of the app shell (owner decision 4): within 7 days of the end, during the grace, when read-only or suspended. */
export function renewalBanner(s: Subscription): RenewalBanner | null {
  switch (s.state) {
    case "trial": return s.daysLeft <= 7 ? { key: "trialEnding", tone: "warn" } : null;
    case "active": return s.daysLeft <= 7 ? { key: "ending", tone: "warn" } : null;
    case "grace": return { key: "grace", tone: "warn" };
    case "read_only": return { key: "readOnly", tone: "error" };
    case "suspended": return { key: "suspended", tone: "error" };
  }
}
