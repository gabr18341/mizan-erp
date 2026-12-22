import "server-only";
import { createServerClient } from "@/lib/supabase/server";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { countsFromRpc } from "./alerts-model";
import type { AlertCounts } from "./alerts-model";

/** The bell's one read: alerts_counts with the user's session client (the RPC authorizes and scopes every count). */
export const alertsRepo = {
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  async counts(companyId: string, branchId: string | null): Promise<ActionResult<AlertCounts>> {
    const db = await createServerClient();
    const { data, error, status } = await db.rpc("alerts_counts", {
      p_company_id: companyId,
      p_filters: branchId ? { branch_ids: [branchId] } : {},
    });
    if (error) {
      const mapped = toActionError({ ...error, status });
      if (mapped.code === "UNKNOWN") console.error("rpc failed", { rpc: "alerts_counts", code: error.code, status });
      return fail(mapped.code, mapped.detail);
    }
    const counts = countsFromRpc(data);
    return counts ? ok(counts) : fail("UNKNOWN");
  },
};
