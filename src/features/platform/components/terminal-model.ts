// Pure rules of the till's way in (nav round N2): which state this device is in, where the till of a terminal opens, and the sentence
// of every refusal of terminal_register / terminal_approve / terminal_revoke (message keys of settings.terminals.errors). The RPCs
// decide; this only chooses what to show.
import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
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

/**
 * The terminals the page knows of: the server's list (RLS) plus the rows learnt from an answer before the page's refresh lands (the
 * terminal just registered, or one adopted after a lost answer: round 1, I-2), so the device never falls back to the form meanwhile.
 */
export function withKnown(terminals: readonly TerminalRow[], known: readonly TerminalRow[]): TerminalRow[] {
  return [...terminals, ...known.filter((k) => !terminals.some((t) => t.id === k.id))];
}

/** The pending row described by terminal_register's answer {id, code, status} (name: what was typed, else the code, as the RPC does). */
export function registeredRow(data: unknown, branchId: string, name: string): TerminalRow | null {
  const d = data as { id?: unknown; code?: unknown } | null;
  if (typeof d?.id !== "string" || typeof d.code !== "string") return null;
  return { id: d.id, code: d.code, name: name.trim() || d.code, status: "pending", branchId, lastSeenAt: null };
}

/**
 * Whether registering this device (again) must wait: the till's database still holds documents of an earlier terminal that never
 * reached the server, and the till would upload them under the NEW terminal's id (one database per company, outbox not keyed by
 * terminal; round 1, I-3). Returns that earlier terminal (when the member can read it) and the count, or null when registering is safe.
 */
export function registerBlockedBy(leftovers: { terminalId: string | null; unsent: number } | null, terminals: readonly TerminalRow[]):
  { terminal: TerminalRow | null; unsent: number } | null {
  if (!leftovers || leftovers.unsent <= 0) return null;
  return { terminal: terminals.find((t) => t.id === leftovers.terminalId) ?? null, unsent: leftovers.unsent };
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
    // terminal_reinstate (nav round N4 item 7): a pending device is approved, not reinstated
    if (e?.field === "status" && e.code === "pending") return "statusPending";
    if (e?.field === "branch_id" && e.code === "inactive") return "branchInactive";
    if (e?.field === "name") return "nameTooLong";
    return "other";
  }
  // the fingerprint clash is handled by adopting the terminal (round 1, I-1); this sentence is for one that could not be read
  if (r.code === "DUPLICATE") return d?.field === "code" ? "duplicateCode" : "duplicate";
  const known = ["BRANCH_OUT_OF_SCOPE", "INSUFFICIENT_PERMISSION", "NOT_FOUND", "RATE_LIMITED", "SUBSCRIPTION_READ_ONLY", "NOT_A_MEMBER", "NOT_AUTHENTICATED"];
  return known.includes(r.code) ? r.code : "other";
}

// ------------------------------------------------------------------ POS quick buttons (nav round N4 item 6)
export const MAX_QUICK_BUTTONS = 30;

/**
 * pos_quick_buttons_set refusals (migration 20270113000006): a button's {line, field, code} under its row (1-based position), the rest on the
 * banner. `tq` = "settings.quick.errors", `te` = "errors".
 */
export function quickErrorsOf(tq: ErrorsTranslator, te: ErrorsTranslator, res: ActionResult<unknown> | undefined): { form: string | null; lines: Record<number, string> } {
  if (!res || res.ok) return { form: null, lines: {} };
  const errors = (res.detail as { errors?: ({ field: string; code: string; line?: number } & Record<string, unknown>)[] } | undefined)?.errors ?? [];
  const lines: Record<number, string> = {};
  const banner: string[] = [];
  for (const e of errors) {
    const key = `${e.field}.${e.code}`;
    const text = tq.has(key) ? tq(key, { max: Number(e.max ?? MAX_QUICK_BUTTONS) }) : tq("invalid");
    if (typeof e.line === "number") lines[e.line] = lines[e.line] ? `${lines[e.line]} · ${text}` : text;
    else banner.push(text);
  }
  if (banner.length > 0) return { form: [...new Set(banner)].join(" · "), lines };
  if (res.code === "VALIDATION_FAILED" && Object.keys(lines).length > 0) return { form: tq("seeLines"), lines };
  if (res.code === "INSUFFICIENT_PERMISSION") return { form: tq("noPermission"), lines };
  return { form: errorMessage(te, res), lines };
}

/** Moves the button at `from` one place up (-1) or down (+1); the list is unchanged at an end. */
export function moveButton<T>(list: T[], from: number, by: -1 | 1): T[] {
  const to = from + by;
  if (to < 0 || to >= list.length) return list;
  const out = [...list];
  [out[from], out[to]] = [out[to], out[from]];
  return out;
}
