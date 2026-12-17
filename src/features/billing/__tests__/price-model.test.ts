import { describe, expect, it } from "vitest";
import { addOnsOffered, priceOf, referenceCode, renewalBanner, subscriptionState } from "../price-model";
import type { PlanPrice } from "../price-model";

// the prices of the pgTAP world (sub_01): dukkan 12 / month, 100 / year, extra branch 5, extra user 2
const dukkan: PlanPrice = {
  code: "dukkan", name: "دكان", nameEn: "Dukkan", maxBranches: 1, maxUsers: 3, maxTerminals: 1,
  priceMonthly: 12, priceYearly: 100, extraBranchMonthly: 5, extraUserMonthly: 2, currency: "USD",
};
const muassasa: PlanPrice = { ...dukkan, code: "muassasa", maxBranches: 10, maxUsers: null, maxTerminals: null, priceMonthly: 59, priceYearly: null, extraBranchMonthly: null, extraUserMonthly: null };

describe("priceOf (migration 20270120000011 decision B; same figures as pgTAP sub_01)", () => {
  it("month: plan + add-ons", () => {
    expect(priceOf(dukkan, "month", 2, 3).total).toBe(28);
  });
  it("year: the yearly price + 12 months of add-ons", () => {
    const p = priceOf(dukkan, "year", 1, 1);
    expect(p).toMatchObject({ base: 100, addOns: 84, total: 184, months: 12 });
  });
  it("year without a yearly price: 12 x monthly", () => {
    expect(priceOf({ ...dukkan, priceYearly: null }, "year", 0, 0).total).toBe(144);
  });
  it("the limits granted: plan + extra branches (terminals too) and users; unlimited stays unlimited", () => {
    expect(priceOf(dukkan, "month", 2, 3)).toMatchObject({ maxBranches: 3, maxUsers: 6, maxTerminals: 3 });
    expect(priceOf(muassasa, "month", 0, 0)).toMatchObject({ maxBranches: 10, maxUsers: null, maxTerminals: null });
  });
  it("counts cents exactly (no float drift)", () => {
    expect(priceOf({ ...dukkan, priceMonthly: 0.1, extraBranchMonthly: 0.2 }, "month", 1, 0).total).toBe(0.3);
    expect(priceOf({ ...dukkan, priceYearly: 99.99, extraUserMonthly: 1.15 }, "year", 0, 3).total).toBe(141.39);
  });
  it("an add-on the plan does not offer costs nothing and is reported as not offered", () => {
    expect(addOnsOffered(muassasa)).toEqual({ branches: false, users: false });
    expect(addOnsOffered(dukkan)).toEqual({ branches: true, users: true });
    expect(priceOf(muassasa, "month", 2, 2).total).toBe(59);
  });
});

describe("referenceCode", () => {
  it("MZ- + the first 8 hex digits, upper case (as subscription_overview)", () => {
    expect(referenceCode("1a2b3c4d-0000-4000-8000-000000000001")).toBe("MZ-1A2B3C4D");
  });
});

describe("subscriptionState and renewalBanner (owner decision 4: 7 days before the end and during grace)", () => {
  const now = Date.parse("2027-01-20T10:00:00Z");
  const day = 86_400_000;
  const at = (d: number) => new Date(now + d * day).toISOString();
  it("trial and active count the days to their own end", () => {
    expect(subscriptionState({ status: "trial", trialEndsAt: at(10), subscriptionEndsAt: null }, now)).toEqual({ state: "trial", daysLeft: 10, endsAt: at(10) });
    expect(subscriptionState({ status: "active", trialEndsAt: at(-90), subscriptionEndsAt: at(5) }, now)).toMatchObject({ state: "active", daysLeft: 5 });
  });
  it("grace for 3 days after the end, then read-only; suspended wins", () => {
    expect(subscriptionState({ status: "active", trialEndsAt: at(-90), subscriptionEndsAt: at(-1) }, now)).toMatchObject({ state: "grace", daysLeft: 2 });
    expect(subscriptionState({ status: "active", trialEndsAt: at(-90), subscriptionEndsAt: at(-4) }, now).state).toBe("read_only");
    expect(subscriptionState({ status: "read_only", trialEndsAt: at(-90), subscriptionEndsAt: at(30) }, now).state).toBe("read_only");
    expect(subscriptionState({ status: "suspended", trialEndsAt: at(-90), subscriptionEndsAt: at(30) }, now).state).toBe("suspended");
  });
  it("a banner only within 7 days of the end, in grace and when read-only", () => {
    expect(renewalBanner({ state: "active", daysLeft: 8, endsAt: "" })).toBeNull();
    expect(renewalBanner({ state: "active", daysLeft: 7, endsAt: "" })).toEqual({ key: "ending", tone: "warn" });
    expect(renewalBanner({ state: "trial", daysLeft: 3, endsAt: "" })).toEqual({ key: "trialEnding", tone: "warn" });
    expect(renewalBanner({ state: "trial", daysLeft: 12, endsAt: "" })).toBeNull();
    expect(renewalBanner({ state: "grace", daysLeft: 2, endsAt: "" })).toEqual({ key: "grace", tone: "warn" });
    expect(renewalBanner({ state: "read_only", daysLeft: -5, endsAt: "" })).toEqual({ key: "readOnly", tone: "error" });
    expect(renewalBanner({ state: "suspended", daysLeft: 0, endsAt: "" })).toEqual({ key: "suspended", tone: "error" });
  });
});
