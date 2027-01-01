// The arithmetic of expense_distribution_post (20270203000004), exactly: what the window shows while typing is what the server will write. Whole numbers only (BigInt), no decimal.js.
// T013 PR 4a. Weights to ten decimals; shares down to the piastre, the piastres left one each to the largest fractions, then the lines' order.
import { parseUnits, roundDiv } from "@/lib/money/decimal-text";
import type { ShareLine, SourceBasis } from "@/types/distributions";

const ZERO = BigInt(0), ONE = BigInt(1), E8 = BigInt(100_000_000), E10 = E8 * BigInt(100);
const u6 = (v: string) => parseUnits(v, 6) ?? ZERO;

/** A line's weight for a way of sharing, in units of 10^-10; null: its kilograms are not known. */
export function weightOf(l: ShareLine, basis: Exclude<SourceBasis, "manual">): bigint | null {
  const u = u6(l.u), ordered = u6(l.ordered);
  if (basis === "quantity") return u * BigInt(10_000);
  if (basis === "value") return roundDiv((parseUnits(l.net, 2) ?? ZERO) * u * E8, ordered);
  const kg = l.weight === null || l.weight.trim() === "" ? null : parseUnits(l.weight, 12);
  return kg === null ? null : roundDiv(kg * u * E10, ordered * BigInt(1_000_000_000_000));
}

/** The shares of an amount (piastres) over the lines something is kept or awaited of; "weight": a line has none; "basis": nothing to share by. */
export function shareOut(amount: bigint, lines: readonly ShareLine[], basis: Exclude<SourceBasis, "manual">): Map<string, bigint> | "weight" | "basis" {
  const live = lines.filter((l) => u6(l.u) > ZERO).map((l, n) => ({ id: l.id, n, w: weightOf(l, basis) }));
  if (live.some((l) => l.w === null)) return "weight";
  const sum = live.reduce((s, l) => s + l.w!, ZERO);
  if (sum === ZERO) return "basis";
  const parts = live.map((l) => ({ id: l.id, n: l.n, f: (amount * l.w!) / sum, m: (amount * l.w!) % sum }));
  let left = amount - parts.reduce((s, p) => s + p.f, ZERO);
  for (const p of [...parts].sort((a, b) => (a.m === b.m ? a.n - b.n : a.m > b.m ? -1 : 1))) {
    if (left <= ZERO) break;
    p.f += ONE;
    left -= ONE;
  }
  return new Map(parts.map((p) => [p.id, p.f]));
}
export const kept = (l: ShareLine) => u6(l.u) > ZERO;

/** What a line still carries of a distribution (one row of purchase_cost_spreads), as its undo takes it off the line: private.purchase_value_unspread, rule 1. All in piastres and millionths. */
export function carried(s: { amount: bigint; live: bigint; returnedThen: bigint }, now: { open: bigint; received: bigint; returned: bigint; transit: bigint; arrived: bigint }): bigint {
  const min = (a: bigint, b: bigint) => (a < b ? a : b);
  const p = min(now.received === s.returnedThen ? s.amount : now.open === ZERO ? ZERO : roundDiv(s.amount * now.open, s.live), now.transit);
  const rest = now.received === s.returnedThen ? ZERO : roundDiv((s.amount - p) * (now.received - now.returned), now.received - s.returnedThen);
  return p + min(rest, now.arrived);
}

/** Each request with the number it is answered by: of an edit, which cancels one and makes another by one request, the one it made. `requests[0]` is what made the row. */
export const requestsOf = (rows: { number: string; requests: string[] }[]): Record<string, string> =>
  Object.fromEntries([...rows.flatMap((r) => r.requests.slice(1).map((x) => [x, r.number])), ...rows.flatMap((r) => r.requests.slice(0, 1).map((x) => [x, r.number]))]);
