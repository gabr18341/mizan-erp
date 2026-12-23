import type { ActionResult } from "@/lib/actions/result";
import type { LookupResult, LookupUse } from "@/types/inventory";

/** A lookup that has not answered by then is abandoned (m3-8): the caller sees a rejection, as for a network failure. */
export const LOOKUP_TIMEOUT_MS = 20_000;

/** One call of /api/inventory/lookup (item_lookup), cancellable, with a timeout. Shared by the items search and the label picker. */
export async function fetchLookup(
  companyId: string,
  q: string,
  opts: { branchId?: string; listId?: string; use?: LookupUse; signal?: AbortSignal } = {},
): Promise<ActionResult<LookupResult>> {
  const sp = new URLSearchParams({ company: companyId, q });
  if (opts.branchId) sp.set("branch", opts.branchId);
  if (opts.listId) sp.set("list", opts.listId);
  if (opts.use) sp.set("use", opts.use);
  // one controller for the caller's cancel and the timeout (AbortSignal.any is too new for the phones in use)
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(new DOMException("lookup timed out", "TimeoutError")), LOOKUP_TIMEOUT_MS);
  const forward = () => ctl.abort(opts.signal?.reason);
  if (opts.signal?.aborted) forward();
  opts.signal?.addEventListener("abort", forward);
  try {
    const res = await fetch(`/api/inventory/lookup?${sp}`, { headers: { Accept: "application/json" }, signal: ctl.signal });
    return (await res.json()) as ActionResult<LookupResult>;
  } finally {
    clearTimeout(timer);
    opts.signal?.removeEventListener("abort", forward);
  }
}
