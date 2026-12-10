import "server-only";
import { createServerClient } from "@/lib/supabase/server";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import { SHIFT_LIST_CAP } from "./model";
import type { ShiftCursor, ShiftRow } from "./model";

// The POS shifts under RLS (pos_shifts_select: pos.use or pos.sync.resolve at the shift's branch) and the two RPCs of the shift pages:
// report_shift_z (the Z / X report; it authorizes itself) and the online pos_shift_close (O41: the shift's cashier or a supervisor).


function readFailed(what: string, error: { code?: string }): never {
  console.error("read failed", { what, code: error.code });
  throw new Error(`read failed: ${what}`);
}


export const posShiftsRepo = {
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  /**
   * One page of the shifts of the member's branches (one branch when chosen), newest first, older than `before` (opened_at), with their
   * terminal's code and name. The over / short is NOT computed here: the service takes it from report_shift_z (round 1, I5).
   */
  async list(companyId: string, branchId: string | null, before: ShiftCursor | null = null): Promise<Omit<ShiftRow, "netDifference" | "lateCash">[]> {
    const db = await createServerClient();
    let q = db.from("pos_shifts")
      .select("id,branch_id,terminal_id,cashier_member_id,status,opened_at,closed_at,closed_by_member_id")
      .eq("company_id", companyId).order("opened_at", { ascending: false }).order("id", { ascending: false }).limit(SHIFT_LIST_CAP);
    if (branchId) q = q.eq("branch_id", branchId);
    // (opened_at, id) < (before): the values are quoted for PostgREST (a time carries ':' and '+'); both are validated by the page
    if (before) q = q.or(`opened_at.lt."${before.openedAt}",and(opened_at.eq."${before.openedAt}",id.lt.${before.id})`);
    const { data, error } = await q;
    if (error) readFailed("pos_shifts", error);
    const ids = [...new Set((data ?? []).map((s) => s.terminal_id))];
    const terms = ids.length ? await db.from("pos_terminals").select("id,code,name").eq("company_id", companyId).in("id", ids) : null;
    if (terms?.error) readFailed("pos_terminals", terms.error);
    const names = new Map((terms?.data ?? []).map((t) => [t.id, `${t.code} · ${t.name}`]));
    return (data ?? []).map((s) => ({
      id: s.id, branchId: s.branch_id, terminalId: s.terminal_id, terminal: names.get(s.terminal_id) ?? null, cashierMemberId: s.cashier_member_id,
      status: s.status === "open" ? "open" : "closed", openedAt: s.opened_at, closedAt: s.closed_at, closedByMemberId: s.closed_by_member_id,
    }));
  },

  /** Who closed a shift and its terminal's name (the Z report does not carry them); null when RLS hides the shift. */
  async extra(companyId: string, shiftId: string): Promise<{ closedByMemberId: string | null; terminal: string | null } | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("pos_shifts").select("closed_by_member_id,terminal_id").eq("company_id", companyId).eq("id", shiftId).maybeSingle();
    if (error) readFailed("pos_shifts", error);
    if (!data) return null;
    const t = await db.from("pos_terminals").select("code,name").eq("company_id", companyId).eq("id", data.terminal_id).maybeSingle();
    return { closedByMemberId: data.closed_by_member_id, terminal: t.data ? `${t.data.code} · ${t.data.name}` : null };
  },

  async z(companyId: string, shiftId: string): Promise<ActionResult<Json>> {
    const db = await createServerClient();
    const { data, error, status } = await db.rpc("report_shift_z", { p_company_id: companyId, p_shift_id: shiftId });
    if (error) {
      const mapped = toActionError({ ...error, status });
      if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
      return fail(mapped.code, mapped.detail);
    }
    return ok(data ?? null);
  },

  /** pos_shift_close online. CASHIER_NOT_UPLOADER (not in the app's error list) is said as INSUFFICIENT_PERMISSION with its reason. */
  async close(companyId: string, shiftId: string, counted: string): Promise<ActionResult<Json>> {
    const db = await createServerClient();
    const { data, error, status } = await db.rpc("pos_shift_close", { p_company_id: companyId, p_shift_id: shiftId, p_counted_cash: Number(counted) });
    if (error) {
      if (error.message === "CASHIER_NOT_UPLOADER") return fail("INSUFFICIENT_PERMISSION", { reason: "cashier_not_uploader" });
      const mapped = toActionError({ ...error, status });
      if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
      return fail(mapped.code, mapped.detail);
    }
    return ok(data ?? null);
  },
};
