// The alerts bell (T7-D): what the bell lists, from the counts of alerts_counts and what the app shell already knows (the dollar rate's
// age, the subscription's end). Pure: safe in the browser and on the server, and small, because it ships in the shell's bundle.
import { hrefWithBranch } from "@/lib/branch/current-branch";

export type AlertKind = "count_late_sales" | "low_stock" | "expiry" | "ar_overdue" | "ap_overdue" | "rate_stale" | "subscription_ending";

/** alerts_counts in the app's words. An ABSENT count means the member may not see it (never "0 because not allowed"). */
export type AlertCounts = { asOf: string; /** posted counts that late till sales reached (T014) */ countLateSales?: number; lowStock?: number; expiry?: number; arOverdue?: number; apOverdue?: number };

/** One line of the bell's panel. href null: an action of the shell (rate_stale opens the rate dialog). */
export type AlertItem = { kind: AlertKind; count: number | null; href: string | null };

/** The page each counted alert opens (the page whose right and branch scope gate the count). */
const PAGES = {
  // first: the stock of these items is wrong until they are counted again
  count_late_sales: "/inventory/counts",
  low_stock: "/inventory/reports/low-stock",
  expiry: "/inventory/reports/expiry",
  ar_overdue: "/sales/debts",
  ap_overdue: "/purchases/payables",
} as const;

const COUNT_KEYS = [
  ["count_late_sales", "countLateSales"],
  ["low_stock", "lowStock"],
  ["expiry", "expiry"],
  ["ar_overdue", "arOverdue"],
  ["ap_overdue", "apOverdue"],
] as const;

/** The subscription alert shows from this many days before the end (the shell's renewal banner uses the same 7). */
export const SUBSCRIPTION_ALERT_DAYS = 7;

export function alertItems(input: {
  companyId: string;
  branchId?: string | null;
  counts: AlertCounts | null;
  rateStale: boolean;
  canRates: boolean;
  subscriptionDaysLeft: number | null;
  canSettings: boolean;
}): AlertItem[] {
  const { companyId, counts } = input;
  const branch = input.branchId ?? null;
  const link = (path: string) => hrefWithBranch(`/${companyId}${path}`, branch);
  const items: AlertItem[] = [];
  if (counts) {
    for (const [kind, key] of COUNT_KEYS) {
      const n = counts[key];
      if (typeof n === "number" && n > 0) items.push({ kind, count: n, href: link(PAGES[kind]) });
    }
  }
  if (input.rateStale && input.canRates) items.push({ kind: "rate_stale", count: null, href: null });
  const days = input.subscriptionDaysLeft;
  if (input.canSettings && days !== null && days <= SUBSCRIPTION_ALERT_DAYS) {
    items.push({ kind: "subscription_ending", count: Math.max(0, days), href: link("/settings/subscription") });
  }
  return items;
}

/** The RPC's JSON as AlertCounts: only a non-negative integer count is kept; anything else (and any other key) is dropped. */
export function countsFromRpc(raw: unknown): AlertCounts | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const r = raw as Record<string, unknown>;
  if (typeof r.as_of !== "string") return null;
  const out: AlertCounts = { asOf: r.as_of };
  for (const [rpcKey, key] of COUNT_KEYS) {
    const v = r[rpcKey];
    if (typeof v === "number" && Number.isInteger(v) && v >= 0) out[key] = v;
  }
  return out;
}

/** The subscription's days left as the bell counts them, from the shell's renewal banner (decided on the server). */
export function subscriptionDaysLeft(renewal: { key: string; days: number } | null | undefined): number | null {
  if (!renewal) return null;
  if (renewal.key === "trialEnding" || renewal.key === "ending") return renewal.days;
  // in the grace or read-only: already ended (renewing is still possible); suspended: nothing to do on the page (the banner says whom to call)
  if (renewal.key === "grace" || renewal.key === "readOnly") return 0;
  return null;
}
