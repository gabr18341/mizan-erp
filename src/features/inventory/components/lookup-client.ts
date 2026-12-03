import type { ActionResult } from "@/lib/actions/result";
import type { LookupResult } from "@/types/inventory";

/** One call of /api/inventory/lookup (item_lookup), cancellable. Shared by the items search and the label picker. */
export async function fetchLookup(
  companyId: string,
  q: string,
  opts: { branchId?: string; listId?: string; signal?: AbortSignal } = {},
): Promise<ActionResult<LookupResult>> {
  const sp = new URLSearchParams({ company: companyId, q });
  if (opts.branchId) sp.set("branch", opts.branchId);
  if (opts.listId) sp.set("list", opts.listId);
  const res = await fetch(`/api/inventory/lookup?${sp}`, { headers: { Accept: "application/json" }, signal: opts.signal });
  return (await res.json()) as ActionResult<LookupResult>;
}
