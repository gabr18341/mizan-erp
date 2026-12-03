// What a bulk price update's answer means and where the dialog goes next (T003 Task 9a, fix round 1). Pure.
// item_prices_bulk_update has no request id yet, so a lost answer must not invite a blind second apply: that would raise the prices twice.
import type { ActionResult } from "@/lib/actions/result";

export type BulkOutcome =
  | { kind: "applied"; updated: number }
  | { kind: "refused"; code: string }
  | { kind: "unknown" };

/** undefined = no answer at all (network, timeout after sending); UNKNOWN = the server could not say what happened. */
export function classifyBulk(res: ActionResult<unknown> | undefined): BulkOutcome {
  if (res === undefined) return { kind: "unknown" };
  if (res.ok) return { kind: "applied", updated: Number((res.data as { updated?: unknown } | null)?.updated ?? 0) || 0 };
  if (res.code === "UNKNOWN") return { kind: "unknown" };
  return { kind: "refused", code: res.code };
}

export type AfterApply = {
  step: "confirm" | "done";
  close: boolean;
  applyDisabled: boolean;
  notice: "refused" | "uncertain" | null;
  updated?: number;
};

/** Never the edit step: a failure is shown where the person is looking (the confirmation). */
export function afterApply(o: BulkOutcome): AfterApply {
  if (o.kind === "applied") return { step: "done", close: true, updated: o.updated, applyDisabled: true, notice: null };
  if (o.kind === "refused") return { step: "confirm", close: false, applyDisabled: false, notice: "refused" };
  return { step: "confirm", close: false, applyDisabled: true, notice: "uncertain" };
}

/** Where to look at the prices an update may have changed: the items list (its price column is the default list's), narrowed to the category. */
export function bulkReviewHref(companyId: string, categoryId?: string): string {
  return `/${companyId}/inventory/items${categoryId ? `?category=${categoryId}` : ""}`;
}
