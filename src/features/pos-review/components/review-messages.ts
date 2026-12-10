// The POS review board's sentences, pure (server and client): the server's codes said with the device's own code→sentence map
// (pos.sync.codes, src/pos/protocol syncCodeKey: one map for the till and the back office), the field errors of a refused document,
// and every answer of sync_issue_resolve. Never a raw code on screen.
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { syncCodeKey } from "@/pos/protocol";
import type { IssueKind, IssuePerson } from "@/types/pos-review";

type FieldErr = { field: string; code: string; line?: number } & Record<string, unknown>;

const fieldErrors = (detail: unknown): FieldErr[] => {
  const errors = (detail as { errors?: unknown } | null | undefined)?.errors;
  return Array.isArray(errors) ? errors.filter((e): e is FieldErr => !!e && typeof e.field === "string" && typeof e.code === "string") : [];
};

/** A code's sentence. posted = the code came with a document that posted (a review), so TOTAL_MISMATCH / EXPIRED_BATCH say so. */
export function codeText(tc: ErrorsTranslator, code: string, posted: boolean): string {
  return tc(syncCodeKey(code, posted));
}

/**
 * The sentences of one field error list. `tr` = sales.posReview (its errors.<field>.<code> and detail.line), `te` = errors. A line is
 * named «السطر n» (1-based as the server counts).
 */
export function fieldSentences(tr: ErrorsTranslator, te: ErrorsTranslator, errors: FieldErr[]): string[] {
  const values = (e: FieldErr) => Object.fromEntries(Object.entries(e).filter(([k, v]) => k !== "field" && k !== "code" && (typeof v === "string" || typeof v === "number"))) as Record<string, string | number>;
  return [...new Set(errors.map((e) => {
    const msg = tr.has(`errors.${e.field}.${e.code}`) ? tr(`errors.${e.field}.${e.code}`) : fieldMessage(te, e.field, e.code, values(e));
    return typeof e.line === "number" ? tr("detail.line", { line: e.line, message: msg }) : msg;
  }))];
}

/** What the server objected to: each code's sentence, and for a refused document's VALIDATION_FAILED the fields it named. */
export function objectionSentences(tc: ErrorsTranslator, tr: ErrorsTranslator, te: ErrorsTranslator, kind: IssueKind, codes: readonly string[], errorDetail: unknown): string[] {
  const out = codes.map((c) => codeText(tc, c, kind === "review"));
  if (kind === "rejected" && codes.includes("VALIDATION_FAILED")) out.push(...fieldSentences(tr, te, fieldErrors(errorDetail)));
  return out;
}

/**
 * The banner of a failed sync_issue_resolve (or null for a success). Order: the document's own refusal of a retry (doc_code: the device's
 * sentence), the RPC's field errors (action, issue, reason, payload, and the document's fields), then the shared code sentence
 * (NOT_FOUND, INSUFFICIENT_PERMISSION, BRANCH_OUT_OF_SCOPE, INSUFFICIENT_STOCK, PERIOD_CLOSED, RATE_LIMITED, …). No answer = network.
 */
export function resolveMessage(tr: ErrorsTranslator, te: ErrorsTranslator, tc: ErrorsTranslator, result: ActionResult<unknown> | undefined | null): string | null {
  if (!result) return te("network");
  if (result.ok) return null;
  const d = result.detail as { doc_code?: unknown } | undefined;
  if (result.code === "VALIDATION_FAILED" && typeof d?.doc_code === "string") return codeText(tc, d.doc_code, false);
  const errors = fieldErrors(result.detail);
  if (result.code === "VALIDATION_FAILED" && errors.length > 0) return fieldSentences(tr, te, errors).join(" · ");
  return errorMessage(te, result) ?? te("UNKNOWN");
}

/** True when the answer says the issue was closed meanwhile (the page should be read again). */
export function isNotOpen(result: ActionResult<unknown> | undefined | null): boolean {
  return !!result && !result.ok && result.code === "VALIDATION_FAILED" && fieldErrors(result.detail).some((e) => e.field === "issue_id" && e.code === "not_open");
}

/** A member as the board names them: the e-mail, else the role's name; unknown = "—". */
export function personText(people: Record<string, IssuePerson>, id: string | null | undefined, roles: ErrorsTranslator): string {
  const p = id ? people[id] : undefined;
  if (!p) return "—";
  if (p.email) return p.email;
  return roles.has(p.role) ? roles(p.role) : p.role;
}

/** The shell's permission hints as the permission keys sync_issue_resolve checks. */
export function heldPermissions(can: { posSyncResolve?: boolean; discountApprove?: boolean; creditOverride?: boolean; priceOverride?: boolean }): string[] {
  return [
    ...(can.posSyncResolve ? ["pos.sync.resolve"] : []),
    ...(can.discountApprove ? ["sales.discount.approve"] : []),
    ...(can.creditOverride ? ["sales.credit.override"] : []),
    ...(can.priceOverride ? ["pos.price.override"] : []),
  ];
}

/** The message key (sales.posReview.perm.<key>) of a permission. */
export const PERMISSION_KEY: Record<string, string> = {
  "pos.sync.resolve": "posSyncResolve", "sales.discount.approve": "discountApprove", "sales.credit.override": "creditOverride", "pos.price.override": "priceOverride",
};
