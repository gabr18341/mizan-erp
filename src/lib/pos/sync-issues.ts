// The rules of the POS sync-issue board (fix wave 6) as pure functions, shared by the repository, the service, the action and the
// screens. The authority is public.sync_issue_resolve (supabase/migrations/20270112000006_pos_server.sql; the SQL wins):
//  - every action needs pos.sync.resolve at the issue's branch;
//  - 'retry' only for an OPEN REJECTED issue that is not CLIENT_UUID_CONFLICT (action/not_retryable);
//  - a corrected payload only for an invoice, and it may differ from what the DEVICE sent (device_payload) only in
//    lines[*].item_id / item_unit_id / batch_id, customer_id and number (payload/edit_not_allowed);
//  - 'discard' closes an open REJECTED issue only (a review: action/not_discardable); a rejected invoice needs a reason on the server
//    (reason/required; at most 400 characters, reason/invalid), and the board asks one for every discard (money or the drawer moved);
//  - 'accept' closes an open REVIEW only (a rejected issue: action/not_applicable): status resolved, resolution 'reviewed', optional
//    note; its codes DISCOUNT_* and MIN_PRICE_* / CREDIT_* / PRICE_OVERRIDE_UNAPPROVED also need sales.discount.approve / sales.credit.override /
//    pos.price.override at the branch, and NEGATIVE_STOCK_SOLD (a device sale below zero in a strict company) inventory.adjust,
//    SALE_BEFORE_COUNT (a sale made before a posted count was counted, T014) inventory.count.post, until a new count covers its items.
// These are hints for the screen: the RPC decides every call.
import { fail, toActionError } from "@/lib/actions/result";
import type { ActionResult, ErrorLike } from "@/lib/actions/result";
import type { IssueDocType, IssueKind, IssueStatus, IssueTab } from "@/types/pos-review";

export const ISSUE_TABS: readonly IssueTab[] = ["rejected", "review", "done"];
/** The board lists at most this many issues per view (a notice says so when it is full). */
export const ISSUE_LIST_CAP = 200;
/** sync_issues.resolution_note: 1..400 characters */
export const REASON_MAX = 400;

export const RESOLVE_PERMISSION = "pos.sync.resolve";
/** The actions of sync_issue_resolve. */
export type ResolveAction = "retry" | "discard" | "accept";
export type ClosePermission = "pos.sync.resolve" | "sales.discount.approve" | "sales.credit.override" | "pos.price.override" | "inventory.adjust" | "inventory.count.post";

const isRecord = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
const text = (v: unknown): string | null => (typeof v === "string" && v !== "" ? v : typeof v === "number" && Number.isFinite(v) ? String(v) : null);

/**
 * The codes of an issue as the server stored them: a rejected document's one refusal (error_code); a review's codes from
 * error_detail.warnings (pos_issue_open stores every review code there), each once, else its error_code.
 */
export function issueCodes(kind: IssueKind, errorCode: string, errorDetail: unknown): string[] {
  if (kind === "review" && isRecord(errorDetail) && Array.isArray(errorDetail.warnings)) {
    const codes = errorDetail.warnings.map((w) => (isRecord(w) && typeof w.code === "string" ? w.code : null)).filter((c): c is string => !!c);
    if (codes.length > 0) return [...new Set(codes)];
  }
  return [errorCode];
}

/** The rights closing a review of these codes needs at its branch (always pos.sync.resolve first). */
export function closePermissions(codes: readonly string[]): ClosePermission[] {
  const out: ClosePermission[] = [RESOLVE_PERMISSION];
  if (codes.some((c) => c.startsWith("DISCOUNT_") || c.startsWith("MIN_PRICE_"))) out.push("sales.discount.approve");
  if (codes.some((c) => c.startsWith("CREDIT_"))) out.push("sales.credit.override");
  if (codes.includes("PRICE_OVERRIDE_UNAPPROVED")) out.push("pos.price.override");
  if (codes.includes("NEGATIVE_STOCK_SOLD")) out.push("inventory.adjust");
  if (codes.includes("SALE_BEFORE_COUNT")) out.push("inventory.count.post");
  return out;
}

/** Of `needed`, the rights the member does not hold. */
export function missingPermissions(needed: readonly string[], held: Iterable<string>): string[] {
  const has = new Set(held);
  return needed.filter((p) => !has.has(p));
}

export type IssueFacts = { kind: IssueKind; status: IssueStatus; docType: IssueDocType; errorCode: string; codes: readonly string[] };
export type IssueActions = {
  /** «أعد المحاولة» */
  retry: boolean;
  /** the retry may carry the whitelisted edits (an invoice) */
  edit: boolean;
  /** «استبعد» (a rejected document only) */
  discard: boolean;
  /** «اعتمد المراجعة» = 'accept' (a review, with every right its codes need) */
  close: boolean;
  /** the rights a review still needs that the member lacks (empty when it can close it, or for a rejected issue) */
  missing: string[];
  /** discarding needs a reason: always on the board (the server insists only for an invoice; a shift, a drawer movement or a close
   *  moves the drawer too) */
  reasonRequired: boolean;
};

/** What the member may do with the issue, by the server's rules, from the rights the member holds (the shell's hints). */
export function issueActions(i: IssueFacts, held: Iterable<string>): IssueActions {
  const none: IssueActions = { retry: false, edit: false, discard: false, close: false, missing: [], reasonRequired: false };
  const has = new Set(held);
  if (i.status !== "open" || !has.has(RESOLVE_PERMISSION)) return none;
  if (i.kind === "rejected") {
    // O41: a document under another member's name is never retried (the server answers action/not_retryable): discard with a reason
    const retry = i.errorCode !== "CLIENT_UUID_CONFLICT" && i.errorCode !== "CASHIER_NOT_UPLOADER";
    return { ...none, retry, edit: retry && i.docType === "invoice", discard: true, reasonRequired: true };
  }
  const missing = missingPermissions(closePermissions(i.codes), has);
  return { ...none, close: missing.length === 0, missing };
}

/** The figures a row shows of the document, read from the payload the device sent. */
export function docFigures(docType: IssueDocType, payload: unknown): { number: string | null; amount: string | null; cashierMemberId: string | null; shiftClientUuid: string | null } {
  const p = isRecord(payload) ? payload : {};
  const totals = isRecord(p.totals) ? p.totals : {};
  switch (docType) {
    case "invoice":
      return { number: text(p.number), amount: text(totals.total), cashierMemberId: text(p.cashier_member_id), shiftClientUuid: text(p.shift_client_uuid) };
    case "shift":
      return { number: null, amount: text(p.opening_cash), cashierMemberId: text(p.cashier_member_id), shiftClientUuid: text(p.client_uuid) };
    case "cash_movement":
      return { number: null, amount: text(p.amount), cashierMemberId: null, shiftClientUuid: text(p.shift_client_uuid) };
    case "shift_close":
      return { number: null, amount: text(p.counted_cash), cashierMemberId: null, shiftClientUuid: text(p.shift_client_uuid) };
  }
}

/** One line's correction: the item, its unit, and the batch (null = the server picks, earliest expiry first). */
export type LineEdit = { itemId: string; itemUnitId: string; batchId: string | null };
/** The only edits sync_issue_resolve accepts on a rejected invoice. Absent = unchanged; customerId null = no customer. */
export type RetryEdits = { customerId?: string | null; number?: string; lines?: Record<number, LineEdit> };

/**
 * The corrected invoice for a retry: the DEVICE's payload with only the whitelisted keys changed (the server compares every other key
 * with device_payload). Null when nothing was edited: the server then retries its stored payload as it is.
 */
export function retryPayload(device: Record<string, unknown>, edits: RetryEdits): Record<string, unknown> | null {
  const lineEdits = Object.entries(edits.lines ?? {});
  if (edits.customerId === undefined && edits.number === undefined && lineEdits.length === 0) return null;
  const out: Record<string, unknown> = { ...device };
  if (edits.customerId !== undefined) out.customer_id = edits.customerId;
  if (edits.number !== undefined) out.number = edits.number;
  if (lineEdits.length > 0 && Array.isArray(device.lines)) {
    out.lines = device.lines.map((line, i) => {
      const e = edits.lines?.[i];
      if (!e || !isRecord(line)) return line;
      const next: Record<string, unknown> = { ...line, item_id: e.itemId, item_unit_id: e.itemUnitId };
      if (e.batchId) next.batch_id = e.batchId;
      else delete next.batch_id;
      return next;
    });
  }
  return out;
}

/** True when the edits change nothing compared with the device's payload (the retry then sends no payload). */
export function editsAreEmpty(device: Record<string, unknown>, edits: RetryEdits): boolean {
  const next = retryPayload(device, edits);
  return next === null || JSON.stringify(next) === JSON.stringify(device);
}

/**
 * sync_issue_resolve's error as an action result. The codes of the catalog (TRD 03 §1) keep their code. A retry raises the DOCUMENT's
 * own refusal (pos_doc_apply), which may be a POS code outside the catalog (CASHIER_NOT_ALLOWED, TOTAL_MISMATCH, TAX_UNEXPLAINED,
 * CLIENT_UUID_CONFLICT, …) or a number already used (unique violation of sales_invoices_number_uq): those become VALIDATION_FAILED with
 * `doc_code` (and the server's detail as `doc_detail`), so the screen says the device code's sentence, never a raw code.
 */
export function resolveError(e: ErrorLike): ActionResult<never> {
  const mapped = toActionError(e);
  if (mapped.code !== "UNKNOWN") return fail(mapped.code, mapped.detail);
  if (e.code === "23505" && `${e.message} ${e.details ?? ""}`.includes("sales_invoices_number_uq")) return fail("VALIDATION_FAILED", { doc_code: "DUPLICATE_NUMBER" });
  // only a raised error (P0001) is the document's refusal; any other error with an upper-case text stays UNKNOWN
  if (e.code === "P0001" && /^[A-Z][A-Z_]{0,63}$/.test(e.message)) {
    let detail: unknown;
    try { detail = e.details ? JSON.parse(e.details) : undefined; } catch { detail = undefined; }
    return fail("VALIDATION_FAILED", detail === undefined ? { doc_code: e.message } : { doc_code: e.message, doc_detail: detail });
  }
  return fail("UNKNOWN");
}
