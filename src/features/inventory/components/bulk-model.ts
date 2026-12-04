// What a bulk price update's answer means and where the dialog goes next (T003 Task 9a, fix round 1). Pure.
// R40 / DB I-5: item_prices_bulk_update takes a request id. The dialog sends one per confirmation and keeps it after an unknown outcome,
// so a retry from the same dialog is answered with the first result and never raises the prices twice; a new confirmation is a new id.
import type { ActionResult } from "@/lib/actions/result";

export type BulkOutcome =
  | { kind: "applied"; updated: number }
  | { kind: "refused"; code: string; conflict?: true }
  | { kind: "unknown" };

/** undefined = no answer at all (network, timeout after sending); UNKNOWN = the server could not say what happened. */
export function classifyBulk(res: ActionResult<unknown> | undefined): BulkOutcome {
  if (res === undefined) return { kind: "unknown" };
  if (res.ok) return { kind: "applied", updated: Number((res.data as { updated?: unknown } | null)?.updated ?? 0) || 0 };
  if (res.code === "UNKNOWN") return { kind: "unknown" };
  const conflict = (res.detail as { errors?: { field?: string; code?: string }[] } | undefined)?.errors
    ?.some((e) => e.field === "request_id" && e.code === "conflict");
  return { kind: "refused", code: res.code, ...(conflict ? { conflict: true as const } : {}) };
}

export type AfterApply = {
  step: "confirm" | "done";
  close: boolean;
  applyDisabled: boolean;
  notice: "refused" | "uncertain" | null;
  updated?: number;
  /** Keep the request id for the next apply of this dialog (a safe retry): only after an unknown outcome. */
  keepKey: boolean;
};

/**
 * Never the edit step: a failure is shown where the person is looking (the confirmation). `retrying`: this apply was a retry of an unknown
 * outcome with the same request id. A refusal of such a retry (a permission check, a rate limit, a lost session) does not say whether the
 * FIRST apply went through, so the id is kept and the retry stays possible; only a success or a request-id conflict ends it.
 */
export function afterApply(o: BulkOutcome, retrying = false): AfterApply {
  if (o.kind === "applied") return { step: "done", close: true, updated: o.updated, applyDisabled: true, notice: null, keepKey: false };
  if (o.kind === "refused") return { step: "confirm", close: false, applyDisabled: false, notice: "refused", keepKey: retrying && !o.conflict };
  // the same request id goes again: the server answers the first result if it was applied, so the retry is safe
  return { step: "confirm", close: false, applyDisabled: false, notice: "uncertain", keepKey: true };
}

/** Where to look at the prices an update may have changed: the items list (its price column is the default list's), narrowed to the category. */
export function bulkReviewHref(companyId: string, categoryId?: string): string {
  return `/${companyId}/inventory/items${categoryId ? `?category=${categoryId}` : ""}`;
}
