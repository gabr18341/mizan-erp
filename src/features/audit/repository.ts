import "server-only";
import { createServerClient } from "@/lib/supabase/server";
import { LABEL_COLUMN, refKey } from "./operations";

export const auditRepo = {
  /**
   * The records of one table the caller can read, [table:id, its name]. RLS decides; a record that is not in the answer is not named, valued or opened by the
   * log. A table he has no grant on, or a read that failed, answers nothing: the lines then stand with their numbers alone.
   */
  async labels(companyId: string, table: string, ids: string[]): Promise<[string, string][]> {
    const column = LABEL_COLUMN[table];
    if (!column || ids.length === 0) return [];
    const db = await createServerClient();
    // the table's name comes from the closed list above; `companies` is its own company
    const from = db.from(table as "customers").select(column === "id" ? "id" : `id,${column}`);
    const { data, error } = await (table === "companies" ? from.eq("id", companyId) : from.eq("company_id", companyId).in("id", ids));
    if (error) {
      console.error("audit names failed", { table, code: error.code });
      return [];
    }
    return (data as unknown as Record<string, unknown>[]).map((r) => [refKey(table, String(r.id)), String(r[column] ?? "")]);
  },
  /** the dollar rate that each of the last rates replaced, by the id of the newer one */
  async ratesBefore(companyId: string): Promise<Map<string, string>> {
    const db = await createServerClient();
    const { data } = await db.from("exchange_rates").select("id,rate").eq("company_id", companyId).eq("currency", "USD").order("effective_at", { ascending: false }).limit(300);
    return new Map((data ?? []).slice(0, -1).map((r, i) => [r.id, String(data![i + 1]!.rate)]));
  },
};
