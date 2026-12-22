import { describe, expect, it } from "vitest";
import { addDays, chartRanges, change, daysBetween, monthEnd, monthsBack, periodRanges, sumRange } from "../trend-math";

describe("dashboard trend dates", () => {
  it("moves across month and year ends", () => {
    expect(addDays("2026-12-31", 1)).toBe("2027-01-01");
    expect(monthsBack("2027-01-15", 1)).toBe("2026-12-01");
    expect(monthsBack("2026-12-21", 5)).toBe("2026-07-01");
    expect(monthEnd("2027-02-10")).toBe("2027-02-28");
    expect(daysBetween("2026-12-30", "2027-01-02")).toEqual(["2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02"]);
  });

  it("compares this month so far with the same days of last month, cut at that month's end", () => {
    expect(periodRanges("2026-12-21", "month")).toEqual({ current: { from: "2026-12-01", to: "2026-12-21" }, previous: { from: "2026-11-01", to: "2026-11-21" } });
    expect(periodRanges("2027-03-31", "month").previous).toEqual({ from: "2027-02-01", to: "2027-02-28" });
  });

  it("compares today with yesterday and 7 days with the 7 before", () => {
    expect(periodRanges("2027-01-01", "today")).toEqual({ current: { from: "2027-01-01", to: "2027-01-01" }, previous: { from: "2026-12-31", to: "2026-12-31" } });
    expect(periodRanges("2026-12-21", "7d")).toEqual({ current: { from: "2026-12-15", to: "2026-12-21" }, previous: { from: "2026-12-08", to: "2026-12-14" } });
  });

  it("the month chart pairs each day with the same day number of last month, none when last month is shorter", () => {
    const r = chartRanges("2027-03-31", "month");
    expect(r.days).toHaveLength(31);
    expect(r.previous[27]).toBe("2027-02-28");
    expect(r.previous[30]).toBeNull();
    expect(chartRanges("2026-12-21", "today").days).toHaveLength(7);
  });

  it("sums a range, a day without sales counting as zero", () => {
    const m = new Map([["2026-12-01", 10], ["2026-12-03", 5]]);
    expect(sumRange(m, { from: "2026-12-01", to: "2026-12-03" })).toBe(15);
  });
});

describe("the change and its meaning", () => {
  it("a rise in sales is good, a rise in expenses is bad", () => {
    expect(change(110, 100)).toEqual({ pct: 10, dir: "up", good: true });
    expect(change(110, 100, false)).toEqual({ pct: 10, dir: "up", good: false });
    expect(change(90, 100, false)).toEqual({ pct: -10, dir: "down", good: true });
  });
  it("no percentage and no judgement against zero, and no change is neutral", () => {
    expect(change(50, 0)).toEqual({ pct: null, dir: "up", good: null });
    expect(change(50, 0, false).good).toBeNull();
    expect(change(-50, 0).good).toBeNull();
    expect(change(0, 0)).toEqual({ pct: null, dir: "flat", good: null });
    expect(change(100, 100)).toEqual({ pct: 0, dir: "flat", good: null });
  });
  it("a loss that shrinks is an improvement", () => {
    expect(change(-50, -100)).toEqual({ pct: 50, dir: "up", good: true });
  });
});
