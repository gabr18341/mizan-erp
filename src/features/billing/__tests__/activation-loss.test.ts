import { describe, expect, it } from "vitest";
import { activationLoss } from "../activation-loss";

const now = Date.parse("2027-01-20T00:00:00Z");
const dukkan = { maxBranches: 1, maxUsers: 3, maxTerminals: 1 };

describe("activationLoss (fix round 1 I1: a manual activation drops paid add-ons and time)", () => {
  it("nothing to lose: a trial company on the plan's base", () => {
    expect(activationLoss({ status: "trial", subscriptionEndsAt: null, maxBranches: 1, maxUsers: 3, maxTerminals: 1 }, dukkan, now)).toBeNull();
  });
  it("names the paid add-ons above the chosen plan", () => {
    expect(activationLoss({ status: "active", subscriptionEndsAt: null, maxBranches: 3, maxUsers: 5, maxTerminals: 3 }, dukkan, now))
      .toEqual({ branches: 2, users: 2, terminals: 2, daysLeft: 0 });
  });
  it("names the remaining paid days of an active subscription", () => {
    expect(activationLoss({ status: "active", subscriptionEndsAt: "2027-02-04T12:00:00Z", maxBranches: 1, maxUsers: 3, maxTerminals: 1 }, dukkan, now))
      .toEqual({ branches: 0, users: 0, terminals: 0, daysLeft: 15 });
  });
  it("an unlimited company moved to a limited plan loses 'unlimited'; a trial's own end is not paid time", () => {
    expect(activationLoss({ status: "trial", subscriptionEndsAt: "2027-03-01T00:00:00Z", maxBranches: 1, maxUsers: null, maxTerminals: null }, dukkan, now))
      .toEqual({ branches: 0, users: "unlimited", terminals: "unlimited", daysLeft: 0 });
  });
});
