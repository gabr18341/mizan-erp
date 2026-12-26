// The device's pos_sync protocol in ONE place (fix wave 3): the request, the answer, the codes the server returns, and the one
// builder from outbox rows to a request. The contract is supabase/migrations/20270112000006_pos_server.sql (pos_sync, pos_doc_sync,
// pos_invoice_apply; the SQL wins) as summarised in TRD 04 §5. A protocol change is made here, and the sync worker, the action's
// envelope schema and the screens follow it.
import type { OutboxKind, PosCashMovementDoc, PosInvoice, PosShiftCloseDoc, PosShiftDoc } from "./types";

/** pos_sync takes at most 50 documents (batch/too_large). */
export const SYNC_MAX_DOCS = 50;
/**
 * The most bytes one upload's documents may take (syncBatchBytes): the device cuts its requests to it (takeBatch, and a single larger
 * document stops the queue as TOO_LARGE) and the upload action refuses a batch above it (syncPosBatchAction). The server-action body limit
 * (next.config.ts serverActions.bodySizeLimit) is NOT what holds a batch down: it was raised for the receipt image to about 4 MB and
 * applies to every action. This cap keeps one pos_sync call small enough for its statement timeout and a slow link.
 */
export const SYNC_MAX_BYTES = 512 * 1024;

// ---------------------------------------------------------------- the request
export type SyncDocKind = OutboxKind;
export type SyncPayload = PosShiftDoc | PosCashMovementDoc | PosInvoice | PosShiftCloseDoc;
/** seq: the device outbox sequence; strictly increasing within a request; the server processes the list in this order. */
export type SyncDoc = { kind: SyncDocKind; seq: number; payload: SyncPayload };
export type SyncBatch = { docs: SyncDoc[] };

// ---------------------------------------------------------------- the answer
export type SyncStatus = "posted" | "duplicate" | "rejected" | "discarded";
export type SyncWarning = { code: string; line?: number; detail?: unknown };
export type SyncResult = {
  kind: SyncDocKind;
  seq: number;
  client_uuid: string;
  status: SyncStatus;
  id?: string;
  number?: string;
  /** a rejected document's issue, or (with status posted) the review the document is held for */
  issue_id?: string;
  error_code?: string;
  error_detail?: unknown;
  warnings?: SyncWarning[];
  late_cash_entry_id?: string;
  journal_entry_id?: string;
  expected_cash?: number | string;
  refund_cash?: number | string;
  difference?: number | string;
  attached_invoices?: number;
  attached_movements?: number;
};
/**
 * read_only (20270120000001, T005 task 2): the company's write window has ended. The documents made inside it were taken; a document
 * dated after it is HELD (listed in `held`) and stays in the device queue.
 */
export type SyncResponse = {
  results: SyncResult[];
  server_time: string;
  read_only?: boolean;
  /**
   * fix round 1 (I1): the held documents are listed here and NOT in results, so a till older than this protocol finds no result for them
   * and keeps them in place (its NO_RESULT stop) instead of marking them rejected; each has the shape of a result (isHeld is true)
   */
  held?: SyncResult[];
  window_ends_at?: string;
  accepted_until?: string;
};

/**
 * A document the server did NOT take because it is dated after the company's write window (pos_sync after expiry, T005 task 2): no issue
 * was opened and nothing was written. It is not a refusal: it stays pending in the queue and uploads once the subscription is renewed.
 */
export const isHeld = (r: Pick<SyncResult, "status" | "error_code">): boolean => r.status === "rejected" && r.error_code === "SUBSCRIPTION_READ_ONLY";

/** posted and duplicate are final: the document is on the server. */
export const isSynced = (s: SyncStatus): boolean => s === "posted" || s === "duplicate";

// ---------------------------------------------------------------- the codes (each has an ar/en message: pos.sync.codes.<CODE>)
/** A document the server refused (it did not post; an issue is open for the back office). */
export const REJECT_CODES = [
  "CASHIER_NOT_ALLOWED",
  // O41 (20270113000012): the document names a cashier (or a shift of a cashier) other than the account that uploaded it
  "CASHIER_NOT_UPLOADER",
  "CLIENT_UUID_CONFLICT",
  "TOTAL_MISMATCH",
  "TAX_UNEXPLAINED",
  "VALIDATION_FAILED",
  "INSUFFICIENT_STOCK",
  "EXPIRED_BATCH",
  "PERIOD_CLOSED",
  "DUPLICATE_NUMBER",
] as const;

/** A document that posted but is held for the manager's review (one review issue lists them). */
export const REVIEW_CODES = [
  "DISCOUNT_DEVICE_APPROVED",
  "CREDIT_DEVICE_APPROVED",
  "MIN_PRICE_DEVICE_APPROVED",
  "DISCOUNT_UNAPPROVED",
  "MIN_PRICE_UNAPPROVED",
  "CREDIT_UNAPPROVED",
  "PRICE_OVERRIDE_UNAPPROVED",
  "SHIFT_CLOSED",
  "SHIFT_UNKNOWN",
  "RATE_OUT_OF_RANGE",
  "TOTAL_MISMATCH",
  "STOCK_DATE_MOVED",
  // a device sale posted below zero stock in a company that forbids negative stock (nav N5 contract): reviewed by a stock holder
  "NEGATIVE_STOCK_SOLD",
  // a sale made on the device before a posted count of its items was counted (T014): the sale stands, the count is corrected
  "SALE_BEFORE_COUNT",
] as const;

/** Warnings only (nothing for anyone to do). */
export const WARNING_CODES = [
  "CLOCK_SKEW",
  "POSTED_IN_LATER_PERIOD",
  "NEGATIVE_STOCK",
  "EXPIRED_BATCH",
  "SHARE_TOKEN_REJECTED",
  "EXPECTED_CASH_MISMATCH",
] as const;

/**
 * Warnings the sales posting returns with an invoice (20270112000002 / 000006) that a retried or uploaded invoice can carry too: they
 * have their own sentence in pos.sync.codes. ZERO_COST is cost-related: only a member with inventory.cost.view is told (the server
 * leaves it out for others, and the review board hides it from a viewer without that right).
 */
export const SALES_WARNING_CODES = ["PRICE_RATE_CHANGED", "RATE_STALE", "RATE_MISSING", "CUSTOMER_LIST_INACTIVE", "ZERO_COST"] as const;

/**
 * Why the upload queue stands still on the device (never a server code; fix wave 3 round 1, I-2). Nothing is ever parked: a document
 * leaves the queue only on the server's own answer for it, so the order the server replays is never broken. Each has a message with
 * what to do (pos.stuck.<code>).
 *  - SHIFT_HELD: the server refused a shift open or close; nothing newer may overtake it until the manager resolves it.
 *  - TOO_LARGE: the head document is larger than any request can carry.
 *  - ENVELOPE: the server refused the request's shape (a version mismatch): nothing is sent until the app is updated.
 *  - TIMEOUT / TRANSPORT / UNKNOWN / NO_RESULT: the head document keeps failing; it is tried again on every run.
 */
export const STUCK_CODES = ["SHIFT_HELD", "TOO_LARGE", "ENVELOPE", "TIMEOUT", "TRANSPORT", "UNKNOWN", "NO_RESULT"] as const;
export type StuckCode = (typeof STUCK_CODES)[number];
/** after this many failed tries of the head document a transient failure is shown as a stuck queue */
export const STUCK_AFTER_ATTEMPTS = 3;

/** Whole-request answers no retry fixes. */
export const STOP_CODES = new Set([
  "TERMINAL_NOT_ACTIVE",
  "NOT_AUTHENTICATED",
  "NOT_A_MEMBER",
  "INSUFFICIENT_PERMISSION",
  "BRANCH_OUT_OF_SCOPE",
  "SUBSCRIPTION_READ_ONLY",
  // migration 20270121000008: a member with two-step on whose session lacks the second step (an old aal1 session); a new online sign-in fixes it
  "MFA_REQUIRED",
]);

/**
 * Whole-request answers that stop SELLING on the device at once (TRD 04 §7, fix wave 3 item 8): the terminal was revoked, the member
 * was removed, deactivated or lost pos.use at the branch, the session ended, or the subscription is read-only. The queue is kept and
 * uploads again after the next successful contact.
 */
export const BLOCK_CODES = new Set(STOP_CODES);
/** Of those, the ones after which the device forgets the cached members (their PIN hashes) and customers. */
export const WIPE_CODES = new Set(["TERMINAL_NOT_ACTIVE", "NOT_A_MEMBER"]);

const KNOWN = new Set<string>([...REJECT_CODES, ...REVIEW_CODES, ...WARNING_CODES, ...SALES_WARNING_CODES]);
/** codes that mean one thing when the document was refused and another when it posted: their posted text has its own key */
const BOTH = new Set(["TOTAL_MISMATCH", "EXPIRED_BATCH"]);
/**
 * The message key of a code (pos.sync.codes.<key>): an unknown code shows the generic text, never the raw code. posted = the code
 * came with a document that posted (a review or a warning), so TOTAL_MISMATCH / EXPIRED_BATCH say so (round 1, m7).
 */
export const syncCodeKey = (code: string | undefined | null, posted = false): string =>
  code && KNOWN.has(code) ? (posted && BOTH.has(code) ? `${code}_POSTED` : code) : "other";

/** The review codes of a posted document (empty when it posted clean). */
export function reviewCodesOf(r: Pick<SyncResult, "status" | "warnings">): string[] {
  if (r.status !== "posted" && r.status !== "duplicate") return [];
  const review = new Set<string>(REVIEW_CODES);
  return [...new Set((r.warnings ?? []).map((w) => w.code).filter((c) => review.has(c)))];
}

/**
 * O41 (nav N4b): the upload action's answer when the request names an uploader that is not the browser's session (an expired session and
 * another account signed in since): VALIDATION_FAILED with this detail. Not an envelope error: the device learns who is signed in.
 */
export const UPLOADER_CHANGED = { field: "uploaderUserId", code: "changed" } as const;
export const isUploaderChanged = (r: { ok: boolean; code?: string; detail?: unknown }): boolean => {
  const d = r.detail as { field?: unknown; code?: unknown } | undefined;
  return !r.ok && r.code === "VALIDATION_FAILED" && d?.field === UPLOADER_CHANGED.field && d?.code === UPLOADER_CHANGED.code;
};

// ---------------------------------------------------------------- the builder
export type OutboxDoc = { key: string; kind: SyncDocKind; seq: number; doc: SyncPayload };

/**
 * M7 (fix round 1): the keys an outbox document holds for the device alone (the invoice's printedCustomer, its buyer as printed at the sale;
 * T7-A1: printedSeller, its seller as printed at the sale). pos_doc_sync refuses an unknown key, so they never go into a request: the
 * payload pos_sync gets is exactly the document without them.
 */
export const LOCAL_ONLY_KEYS = ["printedCustomer", "printedSeller"] as const;
/** What a request sends of an outbox document: the document without its local-only keys (a copy; the stored document is untouched). */
export function syncPayloadOf(doc: SyncPayload): SyncPayload {
  if (!LOCAL_ONLY_KEYS.some((k) => k in doc)) return doc;
  const out: Record<string, unknown> = { ...doc };
  for (const k of LOCAL_ONLY_KEYS) delete out[k];
  return out as SyncPayload;
}

const utf8 = new TextEncoder();
/** The size of one document of a request (its JSON {kind, seq, payload}, UTF-8: Arabic names count two bytes a letter). */
export const syncDocBytes = (d: { kind: string; seq: number; payload: unknown }): number =>
  utf8.encode(JSON.stringify({ kind: d.kind, seq: d.seq, payload: d.payload })).length;
/** The size of an outbox row as a document of a request. */
export const docBytes = (r: OutboxDoc): number => syncDocBytes({ kind: r.kind, seq: r.seq, payload: syncPayloadOf(r.doc) });
/**
 * The bytes of a request's documents, measured the way the device cuts its requests: every document plus a comma between two. What
 * takeBatch returns is never above SYNC_MAX_BYTES by this measure (one document alone: the worker stops at a larger one), and the
 * upload action refuses a batch above it, so the two sides agree on the same number.
 */
export const syncBatchBytes = (docs: readonly { kind: string; seq: number; payload: unknown }[]): number =>
  docs.reduce((n, d) => n + syncDocBytes(d), 0) + Math.max(0, docs.length - 1);

/** The head of the queue that fits one request: at most maxDocs documents and maxBytes, never fewer than one document. */
export function takeBatch<T extends OutboxDoc>(rows: T[], maxDocs = SYNC_MAX_DOCS, maxBytes = SYNC_MAX_BYTES): T[] {
  const out: T[] = [];
  let bytes = 16; // {"docs":[]}
  for (const r of rows) {
    if (out.length >= maxDocs) break;
    const b = docBytes(r) + 1;
    if (out.length > 0 && bytes + b > maxBytes) break;
    out.push(r);
    bytes += b;
  }
  return out;
}

/** The pos_sync request of outbox rows, in outbox order (the server replays the list as it happened: C1). */
export function buildSyncBatch(rows: OutboxDoc[]): SyncBatch {
  const docs = [...rows].sort((a, b) => a.seq - b.seq).map((r) => ({ kind: r.kind, seq: r.seq, payload: syncPayloadOf(r.doc) }));
  for (let i = 1; i < docs.length; i++) {
    if (docs[i].seq <= docs[i - 1].seq) throw new Error("outbox sequence is not strictly increasing");
  }
  return { docs };
}

/** Each row's answer, matched by (kind, seq); rows the server did not answer are left out. */
export function matchResults<T extends OutboxDoc>(rows: T[], res: SyncResponse): { row: T; result: SyncResult }[] {
  const bySeq = new Map(rows.map((r) => [r.seq, r]));
  const out: { row: T; result: SyncResult }[] = [];
  for (const result of res.results ?? []) {
    const row = bySeq.get(Number(result.seq));
    if (row && row.kind === result.kind) {
      out.push({ row, result });
      bySeq.delete(row.seq);
    }
  }
  return out;
}
