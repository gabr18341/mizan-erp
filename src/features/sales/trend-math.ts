/**
 * Date ranges and comparisons for the dashboard's trends (no I/O, so it is unit tested). Every date is an ISO day (yyyy-mm-dd) in the
 * company's own calendar: «today» is the dashboard's `as_of`, never the server's clock.
 */

import type { DayRange, TrendChange, TrendPeriod } from "@/types/sales";

export type { DayRange, TrendPeriod };
export const TREND_PERIODS: readonly TrendPeriod[] = ["today", "7d", "month"];
export const isTrendPeriod = (v: unknown): v is TrendPeriod => typeof v === "string" && (TREND_PERIODS as readonly string[]).includes(v);

const parse = (d: string) => {
  const [y, m, day] = d.slice(0, 10).split("-").map(Number);
  return Date.UTC(y, m - 1, day);
};
const iso = (t: number) => new Date(t).toISOString().slice(0, 10);
const DAY_MS = 86_400_000;

export const addDays = (d: string, n: number) => iso(parse(d) + n * DAY_MS);
export const monthStart = (d: string) => `${d.slice(0, 7)}-01`;
/** The first day of the month `n` months before (n = 1: last month). */
export function monthsBack(d: string, n: number): string {
  const y = Number(d.slice(0, 4));
  const m = Number(d.slice(5, 7)) - 1 - n;
  return iso(Date.UTC(y + Math.floor(m / 12), ((m % 12) + 12) % 12, 1));
}
/** The last day of the month that `d` is in. */
export const monthEnd = (d: string) => addDays(monthsBack(d, -1), -1);
/** The days from..to, both included. */
export function daysBetween(from: string, to: string): string[] {
  const out: string[] = [];
  for (let t = parse(from), end = parse(to); t <= end; t += DAY_MS) out.push(iso(t));
  return out;
}

/**
 * The period shown and the one it is compared with, of the same length:
 * - today: today against yesterday;
 * - 7d: the last 7 days against the 7 before them;
 * - month: this month so far against the same days of last month (to the same day of the month, cut at that month's end).
 */
export function periodRanges(today: string, period: TrendPeriod): { current: DayRange; previous: DayRange } {
  if (period === "today") return { current: { from: today, to: today }, previous: { from: addDays(today, -1), to: addDays(today, -1) } };
  if (period === "7d") return { current: { from: addDays(today, -6), to: today }, previous: { from: addDays(today, -13), to: addDays(today, -7) } };
  const prevStart = monthsBack(today, 1);
  const prevEnd = monthEnd(prevStart);
  const sameDay = `${prevStart.slice(0, 8)}${today.slice(8, 10)}`;
  return { current: { from: monthStart(today), to: today }, previous: { from: prevStart, to: sameDay > prevEnd ? prevEnd : sameDay } };
}

/**
 * The days the daily chart draws and the days it is compared with, index by index. «today» alone is one point, so it shows the last 7
 * days; the month shows every day of this month so far against the same day numbers of last month (a day last month lacks is empty).
 */
export function chartRanges(today: string, period: TrendPeriod): { days: string[]; previous: (string | null)[] } {
  if (period === "month") {
    const days = daysBetween(monthStart(today), today);
    const prevStart = monthsBack(today, 1);
    const prevEnd = monthEnd(prevStart);
    return { days, previous: days.map((d) => { const p = `${prevStart.slice(0, 8)}${d.slice(8, 10)}`; return p > prevEnd ? null : p; }) };
  }
  const days = daysBetween(addDays(today, -6), today);
  return { days, previous: days.map((d) => addDays(d, -7)) };
}

/** Sums a day → amount map over a range. */
export function sumRange(byDay: ReadonlyMap<string, number>, r: DayRange): number {
  let s = 0;
  for (const d of daysBetween(r.from, r.to)) s += byDay.get(d) ?? 0;
  return s;
}

export type Change = TrendChange;

/**
 * The change from `previous` to `current`; `higherIsBetter` false for expenses (the colour follows the meaning, not the direction). Against
 * an earlier figure of zero there is nothing to judge by: no percentage and no better or worse (a new company's first expense is no decline).
 */
export function change(current: number, previous: number, higherIsBetter = true): Change {
  const diff = current - previous;
  const dir = Math.abs(diff) < 0.005 ? "flat" : diff > 0 ? "up" : "down";
  const pct = previous === 0 ? null : Math.round((diff / Math.abs(previous)) * 1000) / 10;
  return { pct, dir, good: dir === "flat" || pct === null ? null : (dir === "up") === higherIsBetter };
}
