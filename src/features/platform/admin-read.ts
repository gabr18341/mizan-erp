import { ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { AdminCompanyRow, CompanyStatus } from "@/types/platform";
import { toAdminCompany } from "./admin-model";
import type { AdminCompany } from "./admin-model";

/** `now`: the server's clock at the read; every state, distance and extension of the page is counted from it, never from the device's. */
export type CompaniesRead = { items: AdminCompany[]; truncated: boolean; now: number };

/** What one read of the companies answers at most (admin_company_list's own default). */
export const PER_READ = 50;
const STORED: readonly CompanyStatus[] = ["trial", "active", "past_due", "read_only", "suspended"];

/**
 * The companies the panel counts, searches and filters: one read per stored status, since a read gives 50 at most. `truncated`: a status filled
 * its read, so there may be more than what is shown and the page says so (paging past it needs a change of the data layer).
 */
export async function readCompanies(read: (status: string) => Promise<ActionResult<AdminCompanyRow[]>>): Promise<ActionResult<CompaniesRead>> {
  const all = await Promise.all(STORED.map((status) => read(status)));
  const items: AdminCompanyRow[] = [];
  let truncated = false;
  for (const res of all) {
    if (!res.ok) return res;
    items.push(...res.data);
    truncated ||= res.data.length >= PER_READ;
  }
  const now = Date.now();
  return ok({ items: items.sort((a, b) => a.name.localeCompare(b.name, "ar")).map((c) => toAdminCompany(c, now)), truncated, now });
}
