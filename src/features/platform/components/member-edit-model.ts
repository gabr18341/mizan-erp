// Pure rules of the member edit dialog (nav round N2, member_update): which roles may hold «all branches», the patch sent, and the
// sentence of every refusal (message keys of settings.members.edit.errors). The RPC decides (last owner, owner-only grants, branches).
import type { ActionResult } from "@/lib/actions/result";

/** The roles an invite (and the edit dialog) offers: never «owner» (member_invite refuses it). */
export const INVITE_ROLES = ["branch_manager", "cashier", "storekeeper", "accountant", "external_accountant", "hr"] as const;

/** Roles that may work in every branch without a list (member_update / member_invite: the others need at least one branch). */
export const ALL_BRANCH_ROLES = ["owner", "accountant", "external_accountant", "hr"] as const;
export const mayHoldAllBranches = (role: string) => (ALL_BRANCH_ROLES as readonly string[]).includes(role);

/** Roles offered in the dialog: the invitable ones, plus «owner» for an owner (only an owner may grant it) or a member who is one. */
export function editableRoles(invitable: readonly string[], callerIsOwner: boolean, currentRole: string): string[] {
  return callerIsOwner || currentRole === "owner" ? ["owner", ...invitable] : [...invitable];
}

export type MemberPatch = { role?: string; allBranches: boolean; branchIds?: string[] };

/**
 * What the dialog sends: the role only when it changed; «all branches» only for a role that may hold it (else the branch list, which
 * must not be empty). Returns the message key of a problem found before sending instead.
 */
export function memberPatch(current: { role: string }, form: { role: string; allBranches: boolean; branchIds: string[] }): MemberPatch | { problem: string } {
  const role = form.role !== current.role ? form.role : undefined;
  if (form.allBranches && mayHoldAllBranches(form.role)) return { role, allBranches: true };
  const branchIds = [...new Set(form.branchIds)];
  if (branchIds.length === 0) return { problem: "branchesRequired" };
  return { role, allBranches: false, branchIds };
}

type Detail = { errors?: { field?: string; code?: string }[]; permission?: string } | undefined;

/** The message key (settings.members.edit.errors.*) of a refused member_update; never a raw code. */
export function memberUpdateErrorKey(r: ActionResult<unknown>): string | null {
  if (r.ok) return null;
  const d = r.detail as Detail;
  if (r.code === "VALIDATION_FAILED") {
    const e = d?.errors?.[0];
    if (e?.field === "role" && e.code === "last_owner") return "lastOwner";
    if (e?.field === "role") return "roleInvalid";
    if (e?.field === "branch_ids" && e.code === "required") return "branchesRequired";
    if (e?.field === "branch_ids" && e.code === "conflict") return "branchesConflict";
    if (e?.field === "branch_ids") return "branchesInvalid";
    return "other";
  }
  if (r.code === "INSUFFICIENT_PERMISSION") return d?.permission === "owner" ? "ownerOnly" : "INSUFFICIENT_PERMISSION";
  return ["NOT_FOUND", "SUBSCRIPTION_READ_ONLY", "NOT_A_MEMBER", "NOT_AUTHENTICATED", "RATE_LIMITED"].includes(r.code) ? r.code : "other";
}

/**
 * The refusals of member_clear_pin, member_invite_reissue, member_invite_cancel and member_reactivate (N5/N6 contracts) as a key of
 * settings.members.act.errors; null = the shared sentence (errorMessage: a plan limit, RATE_LIMITED, a read-only subscription…).
 */
export function memberActError(r: { ok: boolean; code?: string; detail?: unknown } | undefined): string | null {
  if (!r || r.ok) return null;
  const d = r.detail as { errors?: { field?: string; code?: string }[]; permission?: string } | undefined;
  const e = d?.errors?.[0];
  if (r.code === "VALIDATION_FAILED" && e?.field === "member_id") {
    if (e.code === "not_invited") return "notInvited";
    if (e.code === "not_suspended") return "notSuspended";
    if (e.code === "self") return "self";
  }
  if (r.code === "INSUFFICIENT_PERMISSION") return d?.permission === "owner" ? "ownerOnly" : "noPermission";
  if (r.code === "NOT_FOUND") return "notFound";
  return null;
}
