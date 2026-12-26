import { describe, expect, it } from "vitest";
import { alertItems, countsFromRpc } from "../alerts-model";
import type { AlertCounts } from "../alerts-model";

const C = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const base = { companyId: C, counts: null as AlertCounts | null, rateStale: false, canRates: false, subscriptionDaysLeft: null, canSettings: false };

describe("alertItems", () => {
  it("leaves out a zero count and a key the member may not see", () => {
    const items = alertItems({ ...base, counts: { asOf: "t", lowStock: 3, expiry: 0, arOverdue: 2 } });
    expect(items.map((i) => i.kind)).toEqual(["low_stock", "ar_overdue"]);
    expect(items.some((i) => i.kind === "ap_overdue")).toBe(false);
  });

  it("links to the report pages and carries the current branch", () => {
    const items = alertItems({ ...base, branchId: B, counts: { asOf: "t", lowStock: 1, expiry: 1, arOverdue: 1, apOverdue: 1 } });
    expect(items).toEqual([
      { kind: "low_stock", count: 1, href: `/${C}/inventory/reports/low-stock?branch=${B}` },
      { kind: "expiry", count: 1, href: `/${C}/inventory/reports/expiry?branch=${B}` },
      { kind: "ar_overdue", count: 1, href: `/${C}/sales/debts?branch=${B}` },
      { kind: "ap_overdue", count: 1, href: `/${C}/purchases/payables?branch=${B}` },
    ]);
  });

  it("without a chosen branch the links carry none", () => {
    expect(alertItems({ ...base, counts: { asOf: "t", arOverdue: 4 } })).toEqual([{ kind: "ar_overdue", count: 4, href: `/${C}/sales/debts` }]);
  });

  it("no counts (not read yet, or the read failed): only what the shell already knows", () => {
    expect(alertItems({ ...base })).toEqual([]);
    expect(alertItems({ ...base, rateStale: true, canRates: true })).toEqual([{ kind: "rate_stale", count: null, href: null }]);
  });

  it("a stale rate opens the rate dialog (no link), and only for who may enter a rate", () => {
    expect(alertItems({ ...base, rateStale: true, canRates: false })).toEqual([]);
    expect(alertItems({ ...base, rateStale: true, canRates: true })[0]).toEqual({ kind: "rate_stale", count: null, href: null });
  });

  it("the subscription's end: within 7 days and for settings.manage only", () => {
    expect(alertItems({ ...base, subscriptionDaysLeft: 5, canSettings: false })).toEqual([]);
    expect(alertItems({ ...base, subscriptionDaysLeft: 8, canSettings: true })).toEqual([]);
    expect(alertItems({ ...base, branchId: B, subscriptionDaysLeft: 7, canSettings: true })).toEqual([
      { kind: "subscription_ending", count: 7, href: `/${C}/settings/subscription?branch=${B}` },
    ]);
    expect(alertItems({ ...base, subscriptionDaysLeft: 0, canSettings: true })[0].kind).toBe("subscription_ending");
  });
});

describe("countsFromRpc", () => {
  it("keeps the counts the RPC returned and nothing else", () => {
    expect(countsFromRpc({ as_of: "2026-12-20T10:00:00Z", low_stock: 2, ar_overdue: 0, name: "x", amount: 9 })).toEqual({
      asOf: "2026-12-20T10:00:00Z", lowStock: 2, arOverdue: 0,
    });
  });
  it("an absent key stays absent (not allowed is never 0)", () => {
    expect(countsFromRpc({ as_of: "t", expiry: 1 })).toEqual({ asOf: "t", expiry: 1 });
  });
  it("a malformed answer is no answer", () => {
    expect(countsFromRpc(null)).toBeNull();
    expect(countsFromRpc([])).toBeNull();
    expect(countsFromRpc({ low_stock: 1 })).toBeNull();
    // T014: a posted count that late till sales reached; first, and to the counts list in the current branch
    const late = countsFromRpc({ as_of: "t", count_late_sales: 1, low_stock: 2 });
    expect(late).toEqual({ asOf: "t", countLateSales: 1, lowStock: 2 });
    expect(alertItems({ companyId: C, branchId: B, counts: late, rateStale: false, canRates: false, subscriptionDaysLeft: null, canSettings: false })[0]).toEqual({ kind: "count_late_sales", count: 1, href: `/${C}/inventory/counts?branch=${B}` });
    expect(countsFromRpc({ as_of: "t", low_stock: "1" })).toEqual({ asOf: "t" });
    expect(countsFromRpc({ as_of: "t", low_stock: -1 })).toEqual({ asOf: "t" });
  });
});
