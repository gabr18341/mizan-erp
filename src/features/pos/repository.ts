import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { createServerClient } from "@/lib/supabase/server";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

/** One POS RPC with the user's session client; the RPC authorizes (pos.use, the terminal, the branch). */
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    const mapped = toActionError({ ...error, status });
    // Never log the batch: it holds amounts, customers and names.
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  return ok(data ?? null);
}

export const posRepo = {
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },
  bootstrap: (companyId: string, terminalId: string) =>
    call((db) => db.rpc("pos_bootstrap", { p_company_id: companyId, p_terminal_id: terminalId })),
  delta: (companyId: string, terminalId: string, since: string) =>
    call((db) => db.rpc("pos_delta", { p_company_id: companyId, p_terminal_id: terminalId, p_since: since })),
  sync: (companyId: string, terminalId: string, batch: Json) =>
    call((db) => db.rpc("pos_sync", { p_company_id: companyId, p_terminal_id: terminalId, p_batch: batch })),
};
