// The device's pos_sync protocol in ONE place (fix wave 3): the request, the answer, the codes the server returns, and the one
// builder from outbox rows to a request. The contract is supabase/migrations/20270112000006_pos_server.sql (pos_sync, pos_doc_sync,
// pos_invoice_apply; the SQL wins) as summarised in TRD 04 §5. A protocol change is made here, and the sync worker, the action's
// envelope schema and the screens follow it.
import type { OutboxKind, PosCashMovementDoc, PosInvoice, PosShiftCloseDoc, PosShiftDoc } from "./types";

/** pos_sync takes at most 50 documents (batch/too_large). */
export const SYNC_MAX_DOCS = 50;
/** The upload is a server action: Next's body limit is 1 MB (serverActions.bodySizeLimit is not raised). A batch stays at half. */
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
export type SyncResponse = { results: SyncResult[]; server_time: string };

/** posted and duplicate are final: the document is on the server. */
export const isSynced = (s: SyncStatus): boolean => s === "posted" || s === "duplicate";

// ---------------------------------------------------------------- the codes (each has an ar/en message: pos.sync.codes.<CODE>)
/** A document the server refused (it did not post; an issue is open for the back office). */
export const REJECT_CODES = [
  "CASHIER_NOT_ALLOWED",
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
  "DISCOUNT_UNAPPROVED",
  "CREDIT_UNAPPROVED",
  "PRICE_OVERRIDE_UNAPPROVED",
  "SHIFT_CLOSED",
  "SHIFT_UNKNOWN",
  "RATE_OUT_OF_RANGE",
  "TOTAL_MISMATCH",
  "STOCK_DATE_MOVED",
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

/** Device-side reasons a document is parked on the device (not sent again until the cashier asks): never a server code. */
export const PARK_CODES = ["TOO_LARGE", "NO_RESULT", "ENVELOPE_INVALID"] as const;
export type ParkCode = (typeof PARK_CODES)[number];

/** Whole-request answers no retry fixes. */
export const STOP_CODES = new Set([
  "TERMINAL_NOT_ACTIVE",
  "NOT_AUTHENTICATED",
  "NOT_A_MEMBER",
  "INSUFFICIENT_PERMISSION",
  "BRANCH_OUT_OF_SCOPE",
  "SUBSCRIPTION_READ_ONLY",
]);

/**
 * Whole-request answers that stop SELLING on the device at once (TRD 04 §7, fix wave 3 item 8): the terminal was revoked, the member
 * was removed, deactivated or lost pos.use at the branch, the session ended, or the subscription is read-only. The queue is kept and
 * uploads again after the next successful contact.
 */
export const BLOCK_CODES = new Set(STOP_CODES);
/** Of those, the ones after which the device forgets the cached members (their PIN hashes) and customers. */
export const WIPE_CODES = new Set(["TERMINAL_NOT_ACTIVE", "NOT_A_MEMBER"]);

const KNOWN = new Set<string>([...REJECT_CODES, ...REVIEW_CODES, ...WARNING_CODES, ...PARK_CODES]);
/** The message key of a code (pos.sync.codes.<key>): an unknown code shows the generic text, never the raw code. */
export const syncCodeKey = (code: string | undefined | null): string => (code && KNOWN.has(code) ? code : "other");

/** The review codes of a posted document (empty when it posted clean). */
export function reviewCodesOf(r: Pick<SyncResult, "status" | "warnings">): string[] {
  if (r.status !== "posted" && r.status !== "duplicate") return [];
  const review = new Set<string>(REVIEW_CODES);
  return [...new Set((r.warnings ?? []).map((w) => w.code).filter((c) => review.has(c)))];
}

// ---------------------------------------------------------------- the builder
export type OutboxDoc = { key: string; kind: SyncDocKind; seq: number; doc: SyncPayload };

const utf8 = new TextEncoder();
/** The size of a document in the request body (JSON, UTF-8: Arabic names count two bytes a letter). */
export const docBytes = (r: OutboxDoc): number => utf8.encode(JSON.stringify({ kind: r.kind, seq: r.seq, payload: r.doc })).length;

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
  const docs = [...rows].sort((a, b) => a.seq - b.seq).map((r) => ({ kind: r.kind, seq: r.seq, payload: r.doc }));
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
