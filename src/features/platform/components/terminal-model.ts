// Pure rules of the till's way in (nav round N2): which state this device is in, where the till of a terminal opens, and the sentence
// of every refusal of terminal_register / terminal_approve / terminal_revoke (message keys of settings.terminals.errors). The RPCs
// decide; this only chooses what to show.
import type { ActionResult } from "@/lib/actions/result";
import type { TerminalRow } from "@/types/platform";

export type DeviceState =
  | { kind: "none" }
  | { kind: "pending" | "active" | "revoked"; terminal: TerminalRow };

const RANK: Record<TerminalRow["status"], number> = { active: 0, pending: 1, revoked: 2 };

/**
 * The state of THIS device from the terminal ids it remembers (local storage) and the terminals the member can read (RLS): an active
 * one wins, then one waiting for approval, then a revoked one. An id the member cannot read (another company's, deleted, a branch
 * outside his scope) is ignored; none left = the device is not registered.
 */
export function deviceState(localIds: readonly string[], terminals: readonly TerminalRow[]): DeviceState {
  const mine = terminals.filter((t) => localIds.includes(t.id)).sort((a, b) => RANK[a.status] - RANK[b.status]);
  const first = mine[0];
  return first ? { kind: first.status, terminal: first } : { kind: "none" };
}

/** The till of a terminal: the path the till reads (`/pos/<id>`) with the company on the first visit (PosApp resolveCompany). */
export function tillPath(companyId: string, terminalId: string): string {
  return `/pos/${encodeURIComponent(terminalId)}?company=${encodeURIComponent(companyId)}`;
}

type Detail = { errors?: { field?: string; code?: string }[]; field?: string } | undefined;

/**
 * The message key (under settings.terminals.errors) of a failed register / approve / revoke. Every code these RPCs raise has one;
 * anything else falls back to "other" (never a raw code).
 */
export function terminalErrorKey(r: ActionResult<unknown>): string | null {
  if (r.ok) return null;
  const d = r.detail as Detail;
  if (r.code === "VALIDATION_FAILED") {
    const e = d?.errors?.[0];
    if (e?.field === "max_terminals" && e.code === "limit") return "maxTerminals";
    if (e?.field === "status" && e.code === "revoked") return "revoked";
    if (e?.field === "branch_id" && e.code === "inactive") return "branchInactive";
    if (e?.field === "name") return "nameTooLong";
    return "other";
  }
  if (r.code === "DUPLICATE") return "duplicate";
  const known = ["BRANCH_OUT_OF_SCOPE", "INSUFFICIENT_PERMISSION", "NOT_FOUND", "RATE_LIMITED", "SUBSCRIPTION_READ_ONLY", "NOT_A_MEMBER", "NOT_AUTHENTICATED"];
  return known.includes(r.code) ? r.code : "other";
}
