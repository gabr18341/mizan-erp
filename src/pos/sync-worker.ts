// The upload loop (TRD 04 §5): the outbox in its order as ONE ordered `docs` list (protocol.buildSyncBatch; the server replays it as it
// happened, E3-C1), at most 50 documents and SYNC_MAX_BYTES per request (E3-I2), the same request again after a network failure
// (pos_sync is idempotent by client_uuid), exponential backoff with jitter, retry_after on RATE_LIMITED, and a stop on answers no
// retry fixes. One upload at a time across tabs (sync-lock, E3-I1). A request the server cannot take whole (statement timeout, a body
// the transport refused) is halved down to one document.
// Order is never broken (round 1, I-2): a document leaves the queue only on the server's own answer for it; nothing is parked on the
// device. A shift open or close ends its request, and while the server's refusal of one is unresolved nothing newer uploads. A head
// document that keeps failing stops the run and is reported (stuck) with what to do. A page older than the server's build (a stale
// server-action id after a deploy) is reported as such, never as "offline".
// O41 (nav N4b): a request is sent only for the member signed in on the device, and only that member's documents: the queue is uploaded
// up to the first document of another member and stops there (`foreign`; the server would refuse it as CASHIER_NOT_UPLOADER), unless a
// supervisor uploads such documents on purpose for the review board (run({ allowForeign })). The request names the user it is meant for
// (the upload action refuses it (protocol UPLOADER_CHANGED) when the browser's session is another account's: `identityChanged`).
// The transport is injected (the POS page passes syncPosBatchAction), so this module never imports server code.
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { applySyncResults, docOwner, heldBehind, ownPrefix, pendingOutbox } from "./local-repository";
import type { OutboxRow, PosDb } from "./local-repository";
import { buildSyncBatch, docBytes, isHeld, isSynced, isUploaderChanged, matchResults, reviewCodesOf, STOP_CODES, SYNC_MAX_BYTES, SYNC_MAX_DOCS, takeBatch } from "./protocol";
import type { StuckCode, SyncBatch, SyncResponse } from "./protocol";
import type { SyncLock } from "./sync-lock";

/** kept for the callers that size things by it */
export const BATCH_SIZE = SYNC_MAX_DOCS;
const MAX_ATTEMPTS = 8;
/** UNKNOWN answers retried as they are before the request is made smaller */
const UNKNOWN_RETRIES = 3;
/** the detail the repository gives a pos_sync statement timeout (Postgres 57014) */
export const TIMEOUT_DETAIL = { reason: "statement_timeout" } as const;

/** 2 s, 4 s, 8 s ... capped at 5 minutes, ±20% jitter (random() = 0.5 is none). */
export function backoffMs(attempt: number, random: () => number = Math.random): number {
  const base = Math.min(2000 * 2 ** (Math.max(1, attempt) - 1), 300_000);
  return Math.round(base * (0.8 + 0.4 * random()));
}

export type SyncSummary = {
  posted: number;
  rejected: number;
  /** posted, but held for the manager's review */
  review: number;
  /** the server answered at least one request ok in this run: a positive contact (round 1, I-1) */
  contacted?: boolean;
  /** a whole-request answer no retry fixes (protocol.STOP_CODES) */
  stopped?: string;
  offline?: boolean;
  /** the page is older than the server's build: reload to upload */
  stale?: boolean;
  /** another tab (or run) is uploading */
  busy?: boolean;
  /** the head of the queue cannot go now (protocol STUCK_CODES); stuckKey = its outbox key, stuckAttempts = its failed tries */
  stuck?: StuckCode;
  stuckKey?: string;
  stuckAttempts?: number;
  /** O41: the head of the queue is another member's (or the device does not know who is signed in): nothing of it was sent */
  foreign?: boolean;
  /** O41: the session of this browser is not the account the device knows (UPLOADER_CHANGED): learn who is signed in, then try again */
  identityChanged?: boolean;
  /**
   * T005 task 2: the company's write window has ended and the server held this many documents of the last request (dated after it): they
   * stay pending in the queue, the run stops with stopped = SUBSCRIPTION_READ_ONLY, and what the server took is applied (partial).
   */
  readOnlyHeld?: number;
  /**
   * fix round 1 (m1): the server said the company is read-only (pos_sync after the write window) even if it took every document of the
   * run: the till stays in the partial block (no new sale) instead of being unblocked by the accepted upload
   */
  readOnly?: boolean;
  /** a supervisor's upload of other members' documents (run({ allowForeign })): how many the server answered (refused: on the board) */
  foreignSent?: number;
  /**
   * …and how many were NOT sent: a drawer movement whose shift never reached the server would post on the uploader (SHIFT_UNKNOWN), so it is
   * kept on the device for its own cashier's session
   */
  foreignSkipped?: number;
};

/** The account signed in on the device: its user id (named in the request) and its member id (whose documents it uploads). */
export type Uploader = { userId: string; memberId: string | null };

export type SyncWorkerDeps = {
  db: PosDb;
  /** uploaderUserId: the user the request is meant for (the action refuses it under another session: UPLOADER_CHANGED) */
  send: (batch: SyncBatch, uploaderUserId?: string) => Promise<ActionResult<SyncResponse>>;
  /** O41: who is signed in on the device (none = tests of the transport alone: every document is sent) */
  uploader?: () => Promise<Uploader | null>;
  sleep?: (ms: number) => Promise<void>;
  random?: () => number;
  now?: () => Date;
  /** the cross-tab lock; none = this worker only (tests) */
  lock?: SyncLock;
  isOnline?: () => boolean;
  maxBytes?: number;
};

type Sent =
  | { kind: "ok"; res: SyncResponse; attempts: number }
  | { kind: "stop"; code: string }
  | { kind: "offline" }
  | { kind: "stale" }
  | { kind: "envelope" }
  | { kind: "identity" }
  | { kind: "shrink"; code: "TIMEOUT" | "TRANSPORT" | "UNKNOWN"; attempts: number };

const isTimeout = (r: { code: string; detail?: unknown }) =>
  r.code === "UNKNOWN" && (r.detail as { reason?: unknown } | undefined)?.reason === TIMEOUT_DETAIL.reason;


/**
 * The rows the server answered (results) and the rows it HELD (fix round 1, I1: the top-level `held` list; a held answer inside results is
 * read the same way, for safety). A held row is never applied: it stays pending in its place.
 */
function split<T extends Parameters<typeof matchResults>[0][number]>(rows: T[], res: SyncResponse) {
  const all = matchResults(rows, { ...res, results: [...(res.results ?? []), ...(res.held ?? [])] });
  return { matched: all.filter((m) => !isHeld(m.result)), held: all.filter((m) => isHeld(m.result)) };
}

export function createSyncWorker({
  db, send, uploader, sleep = (ms) => new Promise((r) => setTimeout(r, ms)), random = Math.random, now = () => new Date(), lock,
  isOnline = () => typeof navigator === "undefined" || navigator.onLine !== false, maxBytes = SYNC_MAX_BYTES,
}: SyncWorkerDeps) {
  let running: Promise<SyncSummary> | null = null;
  /** the request size this worker uses now: halved on a request the server could not take, doubled back after a success */
  let limit = SYNC_MAX_DOCS;

  async function sendOnce(rows: OutboxRow[], renew: () => Promise<void>, userId?: string): Promise<Sent> {
    const batch = buildSyncBatch(rows);
    for (let attempt = 1; ; attempt++) {
      await renew(); // the lease never runs out during a backoff (round 1, m1)
      let r: ActionResult<SyncResponse>;
      try {
        r = await (userId === undefined ? send(batch) : send(batch, userId));
      } catch (e) {
        if (isStaleActionError(e)) return { kind: "stale" };
        if (e instanceof TypeError || !isOnline()) {
          // a network failure: the same request again later (nothing changed on the device)
          if (attempt >= MAX_ATTEMPTS) return { kind: "offline" };
          await sleep(backoffMs(attempt, random));
          continue;
        }
        // the request did not reach the action whole (a body over the limit, an error page): smaller requests
        return { kind: "shrink", code: "TRANSPORT", attempts: attempt };
      }
      if (r.ok) return { kind: "ok", res: r.data, attempts: attempt };
      if (isUploaderChanged(r)) return { kind: "identity" };
      if (r.code === "RATE_LIMITED") {
        if (attempt >= MAX_ATTEMPTS) return { kind: "offline" };
        const after = Number((r.detail as { retry_after?: unknown } | undefined)?.retry_after);
        await sleep(Number.isFinite(after) && after > 0 ? after * 1000 : backoffMs(attempt, random));
        continue;
      }
      if (STOP_CODES.has(r.code)) return { kind: "stop", code: r.code };
      // the request's shape was refused (the action's schema or pos_sync's envelope): a version mismatch, never one document's fault
      if (r.code === "VALIDATION_FAILED") return { kind: "envelope" };
      // a 15 s statement timeout rolled the whole request back: it is safe to resend, smaller
      if (isTimeout(r)) return { kind: "shrink", code: "TIMEOUT", attempts: attempt };
      if (attempt < UNKNOWN_RETRIES) {
        await sleep(backoffMs(attempt, random));
        continue;
      }
      return { kind: "shrink", code: "UNKNOWN", attempts: attempt };
    }
  }

  /**
   * Ruling D5: a supervisor's upload of other members' documents sends ALL of them (every one is refused CASHIER_NOT_UPLOADER and lands on the
   * review board), from the head of the queue up to the first document of the signed-in member, past a held shift open or close (their
   * order no longer matters: none of them posts). Except a drawer movement whose shift the server does not know: it would post on the
   * uploader as SHIFT_UNKNOWN, so it stays on the device for its own cashier.
   */
  async function foreignPlan(me: string | null): Promise<{ rows: OutboxRow[]; skipped: number }> {
    const pending = await db.outbox.orderBy("seq").filter((r) => r.status === "pending" || r.status === "sending").toArray();
    const rows: OutboxRow[] = [];
    let skipped = 0;
    for (const r of pending) {
      const owner = await docOwner(db, r);
      if (owner !== null && owner === me) break;
      if (r.kind === "cash_movement" && !(await shiftKnown((r.doc as { shift_client_uuid?: string }).shift_client_uuid))) {
        skipped += 1;
        continue;
      }
      rows.push(r);
    }
    return { rows, skipped };
  }

  /** the server holds this shift: its open was answered posted, or the device took it from the server (no open row) */
  async function shiftKnown(shiftId: string | undefined): Promise<boolean> {
    if (!shiftId) return false;
    const open = await db.outbox.get(shiftId);
    if (open) return open.status === "synced";
    return !!(await db.shifts.get(shiftId));
  }

  async function runOnce(renew: () => Promise<void>, allowForeign: boolean): Promise<SyncSummary> {
    const out: SyncSummary = { posted: 0, rejected: 0, review: 0 };
    /** within a run, a request never grows back to a size the server could not take */
    let ceiling = SYNC_MAX_DOCS;
    const stuck = async (code: StuckCode, row: OutboxRow, tries = 0): Promise<SyncSummary> => {
      if (tries > 0) await db.outbox.update(row.key, { attempts: row.attempts + tries, lastError: code });
      return { ...out, stuck: code, stuckKey: row.key, stuckAttempts: row.attempts + tries };
    };
    for (;;) {
      await renew();
      if (allowForeign) {
        const who = uploader ? await uploader() : null;
        if (!who) return { ...out, foreign: true };
        const plan = await foreignPlan(who.memberId);
        out.foreignSkipped = plan.skipped;
        if (plan.rows.length === 0) return out;
        const rows = takeBatch(plan.rows, limit, maxBytes);
        if (docBytes(rows[0]) > maxBytes) return stuck("TOO_LARGE", rows[0]);
        const sent = await sendOnce(rows, renew, who.userId);
        if (sent.kind === "identity") return { ...out, identityChanged: true };
        if (sent.kind === "stale") return { ...out, stale: true };
        if (sent.kind === "offline") return { ...out, offline: true };
        if (sent.kind === "stop") return { ...out, stopped: sent.code };
        if (sent.kind === "envelope") return stuck("ENVELOPE", rows[0]);
        if (sent.kind === "shrink") {
          if (rows.length > 1) {
            limit = Math.max(1, Math.floor(rows.length / 2));
            continue;
          }
          return stuck(sent.code, rows[0], sent.attempts);
        }
        out.contacted = true;
        const { matched, held } = split(rows, sent.res);
        if (sent.res.read_only) out.readOnly = true;
        await applySyncResults(db, matched, sent.res.server_time || now().toISOString());
        out.foreignSent = (out.foreignSent ?? 0) + matched.length;
        for (const { result } of matched) {
          if (isSynced(result.status)) out.posted += 1;
          else out.rejected += 1;
        }
        if (held.length > 0) return { ...out, stopped: "SUBSCRIPTION_READ_ONLY", readOnlyHeld: held.length };
        const answered = new Set(matched.map((m) => m.row.key));
        const missing = rows.find((r) => !answered.has(r.key));
        if (missing) return stuck("NO_RESULT", missing, 1);
        continue;
      }
      // parked movements (round 2) are left in place: read past them so the signed-in member's documents are never starved by them
      const pending = await pendingOutbox(db, SYNC_MAX_DOCS * 20);
      if (pending.length === 0) return out;
      // a shift open / close the server refused holds every newer document until the back office resolves it
      const held = await heldBehind(db);
      let head = held ? pending.filter((r) => r.seq < held.seq) : pending;
      if (head.length === 0) return { ...out, stuck: "SHIFT_HELD", stuckKey: held!.key };
      // O41: only the signed-in member's documents, up to the first of another member (a supervisor's upload for review sends those too)
      const who = uploader ? await uploader() : null;
      if (uploader && !who) return { ...out, foreign: true };
      if (who && !allowForeign) {
        head = await ownPrefix(db, head, who.memberId);
        if (head.length === 0) return { ...out, foreign: true };
      }
      // a document larger than any request can carry: the queue stops at it and says so (never skipped, never parked)
      if (docBytes(head[0]) > maxBytes) return stuck("TOO_LARGE", head[0]);
      let rows = takeBatch(head, limit, maxBytes);
      // a shift open or close ends its request: if the server refuses it, nothing that depends on it has gone after it
      const cut = rows.findIndex((r) => r.kind === "shift" || r.kind === "shift_close");
      if (cut >= 0) rows = rows.slice(0, cut + 1);
      const sent = await sendOnce(rows, renew, who?.userId);
      if (sent.kind === "identity") return { ...out, identityChanged: true };
      if (sent.kind === "stale") return { ...out, stale: true };
      if (sent.kind === "offline") return { ...out, offline: true };
      if (sent.kind === "stop") return { ...out, stopped: sent.code };
      if (sent.kind === "envelope") return stuck("ENVELOPE", rows[0]);
      if (sent.kind === "shrink") {
        ceiling = Math.max(1, Math.min(ceiling, rows.length - 1));
        if (rows.length > 1) {
          limit = Math.max(1, Math.floor(rows.length / 2));
          continue;
        }
        limit = 1;
        // one document still fails: count it and stop this run; it is tried again on the next run, in its place
        return stuck(sent.code, rows[0], sent.attempts);
      }

      out.contacted = true;
      // T005 task 2: a document the server held (dated after the write window) is not applied: it stays pending, and the run stops here
      const { matched, held: heldDocs } = split(rows, sent.res);
      if (sent.res.read_only) out.readOnly = true;
      await applySyncResults(db, matched, sent.res.server_time || now().toISOString());
      for (const { result } of matched) {
        if (isSynced(result.status)) {
          out.posted += 1;
          if (reviewCodesOf(result).length > 0) out.review += 1;
        } else out.rejected += 1;
      }
      if (heldDocs.length > 0) return { ...out, stopped: "SUBSCRIPTION_READ_ONLY", readOnlyHeld: heldDocs.length };
      limit = Math.min(ceiling, limit * 2);
      // a document the server did not answer for stays in its place: count it and stop this run (E3-M15: it is reported, not skipped)
      const answered = new Set(matched.map((m) => m.row.key));
      const missing = rows.find((r) => !answered.has(r.key));
      if (missing) return stuck("NO_RESULT", missing, 1);
    }
  }

  return {
    /** allowForeign: a supervisor uploads another member's documents on purpose (they are refused and land on the review board) */
    run(opts: { allowForeign?: boolean } = {}): Promise<SyncSummary> {
      if (!running) {
        const allowForeign = opts.allowForeign === true;
        const go = lock
          ? lock((renew) => runOnce(renew, allowForeign)).then((r) => r ?? { posted: 0, rejected: 0, review: 0, busy: true })
          : runOnce(async () => {}, allowForeign);
        running = go.finally(() => {
          running = null;
        });
      }
      return running;
    },
  };
}

export type SyncWorker = ReturnType<typeof createSyncWorker>;
