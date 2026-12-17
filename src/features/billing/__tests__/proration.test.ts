import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { changeOpensOn, periodDays, prorateCents, quoteFromJson, quoteOf } from "../proration";
import type { CurrentPeriod, Terms } from "../proration";
import table from "./proration-table.json";

const DAY = 86_400_000;
const NOW = Date.parse("2027-03-10T09:00:00Z");
const iso = (t: number) => new Date(t).toISOString();
/** a current period of `before + after` whole days around NOW (the pgTAP tests.sub_paid shape) */
const period = (over: Partial<CurrentPeriod>, before: number, after: number): CurrentPeriod => ({
  requestId: "b", number: "SR-000001", planCode: "dukkan", period: "month", extraBranches: 0, extraUsers: 0, periodPrice: 12, currency: "USD",
  periodStart: iso(NOW - before * DAY), periodEnd: iso(NOW + after * DAY), ...over,
});
const terms = (over: Partial<Terms>): Terms => ({ planCode: "dukkan", extraBranches: 0, extraUsers: 0, period: "month", currency: "USD", periodPrice: 12, ...over });

describe("the rounding table (identical to pgTAP sub_18)", () => {
  it.each(table)("$cur -> $new, $remaining of $days days", (row) => {
    const cur = prorateCents(Math.round(row.cur * 100), row.remaining, row.days);
    const nw = prorateCents(Math.round(row.new * 100), row.remaining, row.days);
    expect([cur / 100, nw / 100, (nw - cur) / 100]).toEqual([row.curValue, row.newValue, row.diff]);
    // and through the whole quote, with the period laid out around now
    const q = quoteOf({ current: period({ periodPrice: row.cur }, row.days - row.remaining, row.remaining), queued: false,
      terms: terms({ extraBranches: 1, periodPrice: row.new }), creditBalance: 0, now: NOW });
    expect([q.currentValue, q.newValue, q.difference]).toEqual([row.curValue, row.newValue, row.diff]);
  });

  it("the pgTAP file carries the same rows", () => {
    const sql = readFileSync(join(process.cwd(), "supabase/tests/platform_subscriptions/subscriptions.test.sql"), "utf8");
    const block = sql.slice(sql.indexOf("-- proration-table:begin"), sql.indexOf("-- proration-table:end"));
    const rows = [...block.matchAll(/\(([-\d., ]+)\)/g)].map((m) => m[1].split(",").map((x) => Number(x.trim())));
    expect(rows).toEqual(table.map((r) => [r.cur, r.new, r.days, r.remaining, r.curValue, r.newValue, r.diff]));
  });
});

describe("prorateCents: half-up to the cent", () => {
  it("rounds an exact half up", () => {
    expect(prorateCents(1, 1, 2)).toBe(1);        // 0.005 -> 0.01
    expect(prorateCents(3, 1, 2)).toBe(2);        // 0.015 -> 0.02
    expect(prorateCents(105, 14, 28)).toBe(53);   // 0.525 -> 0.53
  });
  it("is exact for large prices", () => {
    expect(prorateCents(99_999_999_999, 365, 366)).toBe(99_726_775_955);
  });
});

describe("periodDays", () => {
  it("counts today as a remaining day and caps at the period", () => {
    expect(periodDays(period({}, 10, 20), NOW)).toEqual({ days: 30, remaining: 20 });
    expect(periodDays(period({}, 10, 20), NOW + 3_600_000)).toEqual({ days: 30, remaining: 20 }); // an hour later: still 20 (ceil)
    expect(periodDays(period({}, -5, 36), NOW)).toEqual({ days: 31, remaining: 31 });             // not started: R = D
  });
});

describe("quoteOf (owner decision 2026-12-17, option 2; same figures as pgTAP sub_12..sub_16)", () => {
  it("upgrade mid-period: pays only the difference (sub_12)", () => {
    const q = quoteOf({ current: period({}, 10, 20), queued: false, terms: terms({ extraBranches: 1, periodPrice: 17 }), creditBalance: 0, now: NOW });
    expect(q).toMatchObject({ mode: "change", periodDays: 30, remainingDays: 20, currentValue: 8, newValue: 11.33, difference: 3.33, amountDue: 3.33, creditEarned: 0 });
  });
  it("downgrade mid-period: a credit, nothing to pay (sub_13)", () => {
    const q = quoteOf({ current: period({ periodPrice: 19, extraBranches: 1, extraUsers: 1 }, 15, 15), queued: false, terms: terms({}), creditBalance: 0, now: NOW });
    expect(q).toMatchObject({ mode: "change", difference: -3.5, amountDue: 0, creditEarned: 3.5, creditUsed: 0 });
  });
  it("a renewal uses the credit: partly, then fully with the rest kept (sub_14)", () => {
    expect(quoteOf({ current: period({}, 15, 15), queued: false, terms: terms({}), creditBalance: 3.5, now: NOW }))
      .toMatchObject({ mode: "renew", grossDue: 12, creditUsed: 3.5, amountDue: 8.5 });
    const full = quoteOf({ current: period({}, 15, 15), queued: false, terms: terms({}), creditBalance: 87.13, now: NOW });
    expect(full).toMatchObject({ mode: "renew", creditUsed: 12, amountDue: 0 });
    expect(full.creditBalance - full.creditUsed).toBeCloseTo(75.13, 10);
  });
  it("no paid period (trial, expired): a renewal at the full price whatever the terms", () => {
    expect(quoteOf({ current: null, queued: false, terms: terms({ planCode: "matjar", periodPrice: 29 }), creditBalance: 0, now: NOW }))
      .toMatchObject({ mode: "renew", amountDue: 29, remainingDays: null });
  });
  it("an upgrade can be paid by the credit", () => {
    expect(quoteOf({ current: period({}, 10, 20), queued: false, terms: terms({ extraBranches: 1, periodPrice: 17 }), creditBalance: 2, now: NOW }))
      .toMatchObject({ creditUsed: 2, amountDue: 1.33 });
  });
  it("the refusals the server would give", () => {
    const up = terms({ extraBranches: 1, periodPrice: 17 });
    expect(quoteOf({ current: period({}, 10, 20), queued: true, terms: up, creditBalance: 0, now: NOW }).problem).toBe("renewal_queued");
    expect(quoteOf({ current: period({}, 10, 20), queued: false, terms: { ...up, currency: "SDG" }, creditBalance: 0, now: NOW }).problem).toBe("currency_mismatch");
    expect(quoteOf({ current: period({}, 10, 20), queued: false, terms: { ...up, period: "year" }, creditBalance: 0, now: NOW }).problem).toBe("change_basis");
    expect(quoteOf({ current: period({}, 10, 20), queued: true, terms: terms({ period: "year", periodPrice: 100 }), creditBalance: 0, now: NOW }))
      .toMatchObject({ mode: "renew", problem: null });   // same terms: a renewal, even yearly
  });
});

describe("quoteFromJson", () => {
  it("reads the server's quote", () => {
    expect(quoteFromJson({ mode: "change", period_days: 30, remaining_days: 15, current_value: 6, new_value: 8.5, difference: 2.5, period_price: 17,
      gross_due: 2.5, credit_balance: 0, credit_used: 0, credit_earned: 0, amount_due: 2.5 })).toMatchObject({ mode: "change", amountDue: 2.5, remainingDays: 15 });
    expect(quoteFromJson({})).toBeNull();
    expect(quoteFromJson(null)).toBeNull();
  });
});

describe("fix round 1", () => {
  it("I1: with a renewal queued, a change opens when the queued period STARTS (current = the queued period), not at its end", () => {
    const queued = period({}, -20, 50);   // the next period: starts in 20 days, ends in 50
    expect(quoteOf({ current: queued, queued: true, terms: terms({ extraBranches: 1, periodPrice: 17 }), creditBalance: 0, now: NOW }).problem).toBe("renewal_queued");
    expect(changeOpensOn(queued)).toBe(queued.periodStart);
    expect(changeOpensOn(queued)).not.toBe(queued.periodEnd);
  });
  it("m4: a year across 29 February counts 366 days (same as pgTAP sub_21)", () => {
    const p = { periodStart: "2028-01-15T00:00:00Z", periodEnd: "2029-01-15T00:00:00Z" };
    expect(periodDays(p, Date.parse("2028-03-01T00:00:00Z"))).toEqual({ days: 366, remaining: 320 });
    const q = quoteOf({ current: { ...period({ period: "year", periodPrice: 100 }, 0, 0), ...p }, queued: false,
      terms: terms({ period: "year", extraBranches: 1, periodPrice: 160 }), creditBalance: 0, now: Date.parse("2028-03-01T00:00:00Z") });
    expect([q.currentValue, q.newValue, q.difference]).toEqual([87.43, 139.89, 52.46]);
  });
});
