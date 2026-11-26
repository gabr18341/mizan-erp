import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { createServerClient } from "@/lib/supabase/server";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

// Runs one RPC with the user's session client; RLS and in-RPC authorization apply.
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    const mapped = toActionError({ ...error, status });
    // Never log details, hint or arguments: they can hold PINs, invite tokens or emails.
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  return ok(data ?? null);
}

/** One function per platform RPC (TRD 03 §3), same name in camelCase. */
export const platformRepo = {
  /** Verified user id of the current session (JWT checked via getClaims), or null. */
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  onboardingCreateCompany: (payload: Json) =>
    call((db) => db.rpc("onboarding_create_company", { p_payload: payload })),

  companyUpdateSettings: (companyId: string, settings: Json) =>
    call((db) =>
      db.rpc("company_update_settings", { p_company_id: companyId, p_settings: settings }),
    ),

  branchUpsert: (companyId: string, branch: Json) =>
    call((db) => db.rpc("branch_upsert", { p_company_id: companyId, p_branch: branch })),

  warehouseUpsert: (companyId: string, warehouse: Json) =>
    call((db) =>
      db.rpc("warehouse_upsert", { p_company_id: companyId, p_warehouse: warehouse }),
    ),

  memberInvite: (companyId: string, email: string, role: string, branchIds: string[]) =>
    call((db) =>
      db.rpc("member_invite", {
        p_company_id: companyId,
        p_email: email,
        p_role: role,
        p_branch_ids: branchIds,
      }),
    ),

  memberAcceptInvite: (token: string) =>
    call((db) => db.rpc("member_accept_invite", { p_token: token })),

  memberSetPin: (companyId: string, pin: string) =>
    call((db) => db.rpc("member_set_pin", { p_company_id: companyId, p_pin: pin })),

  memberUpdate: (companyId: string, memberId: string, patch: Json) =>
    call((db) =>
      db.rpc("member_update", {
        p_company_id: companyId,
        p_member_id: memberId,
        p_patch: patch,
      }),
    ),

  memberSuspend: (companyId: string, memberId: string) =>
    call((db) => db.rpc("member_suspend", { p_company_id: companyId, p_member_id: memberId })),

  roleOverrideSet: (companyId: string, role: string, permission: string, granted: boolean) =>
    call((db) =>
      db.rpc("role_override_set", {
        p_company_id: companyId,
        p_role: role,
        p_permission: permission,
        p_granted: granted,
      }),
    ),

  terminalRegister: (companyId: string, branchId: string, fingerprint: string, name: string) =>
    call((db) =>
      db.rpc("terminal_register", {
        p_company_id: companyId,
        p_branch_id: branchId,
        p_fingerprint: fingerprint,
        p_name: name,
      }),
    ),

  terminalApprove: (companyId: string, terminalId: string) =>
    call((db) =>
      db.rpc("terminal_approve", { p_company_id: companyId, p_terminal_id: terminalId }),
    ),

  terminalRevoke: (companyId: string, terminalId: string) =>
    call((db) =>
      db.rpc("terminal_revoke", { p_company_id: companyId, p_terminal_id: terminalId }),
    ),

  adminCompanyList: (filters: Json = {}) =>
    call((db) => db.rpc("admin_company_list", { p_filters: filters })),

  adminSubscriptionActivate: (
    companyId: string,
    planCode: string,
    months: number,
    paymentNote: string,
  ) =>
    call((db) =>
      db.rpc("admin_subscription_activate", {
        p_company_id: companyId,
        p_plan_code: planCode,
        p_months: months,
        p_payment_note: paymentNote,
      }),
    ),

  adminSubscriptionExtend: (companyId: string, months: number, paymentNote: string) =>
    call((db) =>
      db.rpc("admin_subscription_extend", {
        p_company_id: companyId,
        p_months: months,
        p_payment_note: paymentNote,
      }),
    ),

  adminCompanySuspend: (companyId: string, reason: string) =>
    call((db) =>
      db.rpc("admin_company_suspend", { p_company_id: companyId, p_reason: reason }),
    ),

  approvalRequest: (
    companyId: string,
    approverMemberId: string,
    pin: string,
    permission: string,
  ) =>
    call((db) =>
      db.rpc("approval_request", {
        p_company_id: companyId,
        p_approver_member_id: approverMemberId,
        p_pin: pin,
        p_permission: permission,
      }),
    ),

  auditLogList: (companyId: string, filters: Json = {}) =>
    call((db) => db.rpc("audit_log_list", { p_company_id: companyId, p_filters: filters })),
};

export type PlatformRepo = typeof platformRepo;
