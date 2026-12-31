import { describe, expect, it, vi } from "vitest";
import { ok } from "@/lib/actions/result";
import type { AdminCompanyRow } from "@/types/platform";
import { adminHref, adminOverviewOf, adminView, extendedEnd, inFilter, leftOf, mainAction, pageOf, searchCompanies, toAdminCompany } from "../admin-model";
import { readCompanies } from "../admin-read";

const NOW = Date.parse("2026-12-28T09:00:00Z");
const co = (o: Partial<AdminCompanyRow>): AdminCompanyRow => ({ id: "c", name: "ب", status: "active", planCode: "dukkan", trialEndsAt: null, subscriptionEndsAt: null, maxBranches: 1, maxTerminals: 1, maxUsers: 1, ...o });
const state = (o: Partial<AdminCompanyRow>) => toAdminCompany(co(o), NOW).state;

describe("where a company stands", () => {
  it("the date decides, not a stored status that stays active after the end", () => {
    expect(state({ subscriptionEndsAt: "2027-02-01T00:00:00Z" })).toBe("active");
    expect(state({ subscriptionEndsAt: "2026-12-27T00:00:00Z" })).toBe("grace");
    expect(state({ subscriptionEndsAt: "2026-12-01T00:00:00Z" })).toBe("read_only");
    expect(state({ status: "trial", planCode: null, trialEndsAt: "2026-12-30T00:00:00Z" })).toBe("trial");
    expect(state({ status: "trial", planCode: null, trialEndsAt: "2026-12-01T00:00:00Z" })).toBe("read_only");
    expect(state({ status: "suspended", subscriptionEndsAt: "2027-02-01T00:00:00Z" })).toBe("suspended");
    expect(state({ status: "past_due" })).toBe("grace");
  });
  it("counts days by the Khartoum calendar", () => {
    // 23:00 UTC is already the next day in Khartoum
    expect(toAdminCompany(co({ subscriptionEndsAt: "2026-12-28T23:00:00Z" }), NOW).daysLeft).toBe(1);
    expect(toAdminCompany(co({ subscriptionEndsAt: "2026-12-28T10:00:00Z" }), NOW).daysLeft).toBe(0);
    expect(toAdminCompany(co({ subscriptionEndsAt: "2026-12-26T10:00:00Z" }), NOW).daysLeft).toBe(-2);
    expect(toAdminCompany(co({}), NOW).daysLeft).toBeNull();
  });
  it("one that ended earlier today is over, one that ends tonight is not", () => {
    const at = (iso: string) => leftOf(toAdminCompany(co({ subscriptionEndsAt: iso }), NOW));
    expect(at("2026-12-28T08:00:00Z")).toEqual({ key: "ended", days: 0, tone: "over" });
    expect(at("2026-12-28T10:00:00Z")).toEqual({ key: "endsIn", days: 0, tone: "soon" });
    expect(at("2026-12-26T10:00:00Z")).toEqual({ key: "ended", days: 2, tone: "over" });
    expect(at("2027-01-04T10:00:00Z")).toEqual({ key: "endsIn", days: 7, tone: "soon" });
    expect(at("2027-01-05T10:00:00Z")).toEqual({ key: "endsIn", days: 8, tone: undefined });
    expect(leftOf(toAdminCompany(co({}), NOW))).toBeNull();
  });
  it("«late» is the grace and the read-only together, as the overview's card counts them", () => {
    expect((["active", "trial", "grace", "read_only", "suspended"] as const).filter((state) => inFilter({ state }, "late"))).toEqual(["grace", "read_only"]);
    expect(inFilter({ state: "active" }, null)).toBe(true);
    expect(inFilter({ state: "grace" }, "read_only")).toBe(false);
    expect(adminView({ state: "late" }).state).toBe("late");
  });
  it("leads with the action the server accepts", () => {
    expect(mainAction({ state: "active", planCode: "p" })).toBe("extend");
    expect(mainAction({ state: "read_only", planCode: "p" })).toBe("extend");
    expect(mainAction({ state: "read_only", planCode: null })).toBe("activate");
    expect(mainAction({ state: "suspended", planCode: "p" })).toBe("activate");
    expect(mainAction({ state: "trial", planCode: null })).toBe("activate");
  });
});

it("the overview counts by state and lists what ends soon, the nearest first", () => {
  const o = adminOverviewOf([
    co({ id: "far", subscriptionEndsAt: "2027-06-01T00:00:00Z" }), co({ id: "month", subscriptionEndsAt: "2027-01-20T09:00:00Z" }),
    co({ id: "grace", subscriptionEndsAt: "2026-12-26T10:00:00Z" }), co({ id: "trial", status: "trial", planCode: null, trialEndsAt: "2026-12-30T09:00:00Z" }),
    co({ id: "old", subscriptionEndsAt: "2026-10-01T00:00:00Z" }), co({ id: "off", status: "suspended", subscriptionEndsAt: "2026-12-30T00:00:00Z" }),
  ].map((c) => toAdminCompany(c, NOW)));
  expect(o.counts).toEqual({ active: 2, trial: 1, grace: 1, read_only: 1, suspended: 1 });
  expect([o.total, o.endingWeek, o.trialsEndingWeek]).toEqual([6, 1, 1]);
  expect(o.ending.map((c) => c.id)).toEqual(["grace", "trial", "month"]);
});

describe("the end after an extension", () => {
  it("starts at the end, or now when it passed; a short month keeps its last day", () => {
    expect(extendedEnd("2027-03-14T08:00:00.000Z", 1, NOW)).toBe("2027-04-14T08:00:00.000Z");
    expect(extendedEnd("2026-10-01T00:00:00Z", 1, NOW)).toBe("2027-01-28T09:00:00.000Z");
    expect(extendedEnd("2027-01-31T00:00:00Z", 1, NOW)).toBe("2027-02-28T00:00:00.000Z");
    expect(extendedEnd(null, 12, NOW)).toBe("2027-12-28T09:00:00.000Z");
    for (const m of [0, 37, 1.5, Number.NaN]) expect(extendedEnd(null, m, NOW)).toBeNull();
  });
});

describe("the address", () => {
  it("what it cannot be is the default", () => {
    expect(adminView({})).toEqual({ tab: "overview", q: "", state: null, requests: "pending", page: 1 });
    expect(adminView({ tab: "x", state: "y", status: "z", page: "-1" })).toEqual(adminView({}));
    expect(adminView({ tab: ["companies"], q: " نور ", state: "grace", page: "3" })).toMatchObject({ tab: "companies", q: "نور", state: "grace", page: 3 });
  });
  it("is written and read back", () => {
    expect(adminHref("overview")).toBe("/admin");
    const href = adminHref("companies", { q: "نور & أولاده", state: "read_only", page: 2 });
    expect(adminView(Object.fromEntries(new URL(href, "https://x").searchParams))).toMatchObject({ tab: "companies", q: "نور & أولاده", state: "read_only", page: 2 });
    expect(adminHref("requests", { requests: "pending", page: 1 })).toBe("/admin?tab=requests");
  });
});

describe("reading the companies", () => {
  const rows = (n: number, name: string) => ok(Array.from({ length: n }, (_, i) => co({ id: `${name}${i}`, name })));
  it("reads each status, in one list by name", async () => {
    const read = vi.fn(async (s: string) => (s === "trial" ? rows(1, "ب") : s === "active" ? rows(1, "أ") : rows(0, "")));
    const res = await readCompanies(read);
    expect(res.ok && res.data.items.map((c) => c.name)).toEqual(["أ", "ب"]);
    expect(res.ok && res.data.truncated).toBe(false);
    expect(read.mock.calls.flat()).toEqual(["trial", "active", "past_due", "read_only", "suspended"]);
  });
  it("says when a status filled its read; a failed read fails the whole", async () => {
    expect(await readCompanies(async (s) => (s === "active" ? rows(50, "أ") : rows(0, "")))).toMatchObject({ ok: true, data: { truncated: true } });
    expect(await readCompanies(async (s) => (s === "active" ? { ok: false, code: "UNKNOWN" } as never : rows(1, "أ")))).toMatchObject({ ok: false, code: "UNKNOWN" });
  });
  it("searches by a part of the name and pages what was read", () => {
    const all = [co({ name: "Nour" }), co({ name: "بقالة النور" })].map((c) => toAdminCompany(c, NOW));
    expect(searchCompanies(all, "nou")).toHaveLength(1);
    expect(searchCompanies(all, "")).toHaveLength(2);
    expect(pageOf([1, 2, 3], 1, 2)).toEqual({ items: [1, 2], page: 1, more: true });
    expect(pageOf([1, 2, 3], 2, 2)).toEqual({ items: [3], page: 2, more: false });
    // the last row of page 2 was just decided: page 1, full to the edge; nothing at all stays page 1
    expect(pageOf([1, 2], 2, 2)).toEqual({ items: [1, 2], page: 1, more: false });
    expect(pageOf([], 3, 2)).toEqual({ items: [], page: 1, more: false });
  });
});
