import type { ActionResult } from "@/lib/actions/result";
import { fixOf } from "@/lib/nav/fix-links";
import type { FixRef } from "@/lib/nav/fix-links";

// Its own module, not quote-model: only the quote's page needs the fix map; the quote form would load it with the page (bundle).
/**
 * The fix of a quote refusal with the record it names (Task 9 fix round 1): fixOf knows the kind of fix but not the id, which the quote
 * page has: its customer (stopped, closed to the branch, another currency) or the stopped item of the refused line. Back to the quote.
 */
export function quoteFix(refusal: ActionResult<unknown> | null | undefined, quote: { customerId: string; lines: { lineNo: number; itemId: string }[] }): FixRef | null {
  const fix = fixOf(refusal);
  if (!fix) return null;
  if (fix.id === "customer") return { id: "customer", recordId: quote.customerId };
  if (fix.id === "item") {
    const line = (fix.error as { line?: unknown } | undefined)?.line;
    const itemId = quote.lines.find((l) => l.lineNo === line)?.itemId;
    return itemId ? { id: "item", recordId: itemId } : null;
  }
  return { id: fix.id };
}

