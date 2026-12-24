import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { isClosed } from "@/lib/actions/closed-session";
import { createServerClient } from "@/lib/supabase/server";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

/** One POS RPC with the user's session client; the RPC authorizes (pos.use, the terminal, the branch). */
async function call(run: (db: Db) => PromiseLike<Rpc>, mark = false): Promise<ActionResult<Json>> {
  // T010: no mark for the till: it stays where it is with its sales and says itself that its session was closed (terminal.ts)
  const db = await createServerClient({ mark });
  const { data, error, status } = await run(db);
  if (error) {
    // the 15 s statement timeout of pos_sync / pos_bootstrap / pos_delta (57014): the request rolled back whole; the device
    // makes it smaller (sync-worker TIMEOUT_DETAIL)
    if (error.code === "57014") return fail("UNKNOWN", { reason: "statement_timeout" });
    const mapped = toActionError({ ...error, status });
    // Never log the batch: it holds amounts, customers and names.
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  return ok(data ?? null);
}

export const posRepo = {
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient({ mark: false });
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },
  /** T010: has this device's session been closed elsewhere? (one small read; anything but that refusal is «no») */
  async sessionClosed(): Promise<boolean> {
    const { error } = await (await createServerClient({ mark: false })).from("companies").select("id").limit(1);
    return isClosed(error);
  },
  bootstrap: (companyId: string, terminalId: string) =>
    call((db) => db.rpc("pos_bootstrap", { p_company_id: companyId, p_terminal_id: terminalId })),
  delta: (companyId: string, terminalId: string, since: string) =>
    call((db) => db.rpc("pos_delta", { p_company_id: companyId, p_terminal_id: terminalId, p_since: since })),
  sync: (companyId: string, terminalId: string, batch: Json) =>
    call((db) => db.rpc("pos_sync", { p_company_id: companyId, p_terminal_id: terminalId, p_batch: batch })),
  // the PIN is never logged (call() logs only the error code and status)
  posPinSet: (companyId: string, pin: string | null, currentPin: string | null) =>
    call((db) => db.rpc("pos_pin_set", {
      p_company_id: companyId, p_pin: pin as string, ...(currentPin ? { p_current_pin: currentPin } : {}),
    }), true), // a page of the app, not the till
};
