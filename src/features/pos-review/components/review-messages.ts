// The POS review board's sentences, pure (server and client): the server's codes said with the device's own code→sentence map
// (pos.sync.codes, src/pos/protocol syncCodeKey: one map for the till and the back office), the field errors of a refused document,
// and every answer of sync_issue_resolve. Never a raw code on screen.
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { REVIEW_CODES, syncCodeKey } from "@/pos/protocol";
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
 * The warning codes of a retried invoice that are said in the "server notes" banner: each once; the review codes are left out (the
 * separate review alert announces them); ZERO_COST (cost-related) only to a member who holds inventory.cost.view (final wave S3).
 */
export function retryWarningCodes(codes: readonly unknown[], opts: { costView: boolean }): string[] {
  const review = new Set<string>(REVIEW_CODES);
  return [...new Set(codes.filter((c): c is string => typeof c === "string"))].filter((c) => !review.has(c) && (opts.costView || c !== "ZERO_COST"));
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
  // accepting a device sale below zero stock also needs inventory.adjust at the branch (NEGATIVE_STOCK_SOLD, nav N5 contract)
  if (result.code === "INSUFFICIENT_PERMISSION" && (result.detail as { permission?: unknown } | undefined)?.permission === "inventory.adjust") return tr("errors.acceptNeedsAdjust");
  // closing a late sale without a new count also needs the right to post counts (SALE_BEFORE_COUNT, T014)
  if (result.code === "INSUFFICIENT_PERMISSION" && (result.detail as { permission?: unknown } | undefined)?.permission === "inventory.count.post") return tr("errors.acceptNeedsCountPost");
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
export function heldPermissions(can: { posSyncResolve?: boolean; discountApprove?: boolean; creditOverride?: boolean; priceOverride?: boolean; stockAdjust?: boolean; stockCountPost?: boolean }): string[] {
  return [
    ...(can.posSyncResolve ? ["pos.sync.resolve"] : []),
    ...(can.discountApprove ? ["sales.discount.approve"] : []),
    ...(can.creditOverride ? ["sales.credit.override"] : []),
    ...(can.priceOverride ? ["pos.price.override"] : []),
    ...(can.stockAdjust ? ["inventory.adjust"] : []),
    ...(can.stockCountPost ? ["inventory.count.post"] : []),
  ];
}

/** The message key (sales.posReview.perm.<key>) of a permission. */
export const PERMISSION_KEY: Record<string, string> = {
  "pos.sync.resolve": "posSyncResolve", "sales.discount.approve": "discountApprove", "sales.credit.override": "creditOverride", "pos.price.override": "priceOverride",
  "inventory.adjust": "stockAdjust", "inventory.count.post": "stockCountPost",
};

/** How an issue ended, as a message key of sales.posReview: its resolution when known, else its status. */
export function outcomeKey(r: { resolution: string | null; status: string }): string {
  return r.resolution && ["retry", "discard", "reviewed", "attached", "superseded"].includes(r.resolution) ? `resolution.${r.resolution}` : `status.${r.status}`;
}

/** The badge tone of an issue: open = draft; a discarded rejected document = cancelled; anything resolved (retried, approved, attached) = posted. */
export function outcomeTone(r: { resolution: string | null; status: string }): "draft" | "posted" | "cancelled" {
  if (r.status === "open") return "draft";
  // replaced by the cashier's own close (N6 rule F): never posted, so never shown as posted
  return r.status === "discarded" || r.resolution === "discard" || r.resolution === "superseded" ? "cancelled" : "posted";
}

/**
 * A number the DEVICE sent, before any formatting (round 1, I-2): absent; a clean decimal (digits, optional sign, at most `maxDecimals`
 * places) that may be formatted; or anything else, which must be shown as the raw text the till sent — never as 0 and never rounded.
 */
export type DeviceNumber = { kind: "none" } | { kind: "ok"; value: string } | { kind: "raw"; raw: string };
export function deviceNumber(v: unknown, maxDecimals = 2): DeviceNumber {
  if (v === null || v === undefined || v === "") return { kind: "none" };
  if (typeof v === "number") return Number.isFinite(v) ? deviceNumber(String(v), maxDecimals) : { kind: "raw", raw: String(v) };
  if (typeof v !== "string") return { kind: "raw", raw: JSON.stringify(v) };
  const m = /^-?\d+(?:\.(\d+))?$/.exec(v);
  if (!m || (m[1]?.length ?? 0) > maxDecimals) return { kind: "raw", raw: v };
  return { kind: "ok", value: v };
}
