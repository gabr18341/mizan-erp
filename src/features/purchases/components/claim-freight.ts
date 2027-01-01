// What a claim with its freight will ask of the supplier (T013 PR 5a), in integers and by the server's own arithmetic (purchase_claim_post, private.purchase_currency_share). It is
// reckoned from what the page read last, never from what a form kept. Loaded with the claim dialogs alone.
import { parseUnits, roundDiv, unitsToFixed } from "@/lib/money/decimal-text";
import type { ClaimableLine, ClaimImport } from "@/types/claims";

const ZERO = BigInt(0);
const at = (v: string | number | undefined, scale: number) => parseUnits(String(v ?? 0), scale) ?? ZERO;
const least = (a: bigint, b: bigint) => (a < b ? a : b);

/** `lines`: of today; `asked`: line -> the quantity typed, in the line's unit. A line that is not there any more, or whose costs are not known, counts 0. */
export function claimAsks(lines: ClaimableLine[], asked: Record<string, string>, { rate, credit }: ClaimImport): { freight: string; total: string; /** an expense was distributed on the goods asked for (on any, while none is) */ carries: boolean } {
  let expense = ZERO, goods = ZERO;
  const any = lines.some((l) => at(asked[l.lineId], 6) > ZERO), carries = lines.some((l) => at(l.expenseTransit, 2) > ZERO && (!any || at(asked[l.lineId], 6) > ZERO));
  for (const l of lines) {
    const open = at(l.baseOpen ?? l.open, 6), qty = least(roundDiv(at(asked[l.lineId], 6) * at(l.factor ?? 1, 6), BigInt(1_000_000)), open);
    if (qty <= ZERO) continue;
    expense += roundDiv(at(l.expenseTransit, 2) * qty, open);
    const ordered = at(l.ordered, 6), taken = at(l.taken, 6), net = at(l.net, 2);
    if (ordered > ZERO) goods += roundDiv(net * (taken + qty), ordered) - roundDiv(net * taken, ordered);
  }
  if (credit) {
    const left = at(credit.left, 2), held = at(credit.held, 2);
    goods -= least(goods >= held ? left : roundDiv(left * goods, held), goods);
  }
  const per = at(rate, 8), freight = per > ZERO ? roundDiv(expense * BigInt(100_000_000), per) : ZERO;
  return { freight: unitsToFixed(freight, 2), total: unitsToFixed(goods + freight, 2), carries };
}
