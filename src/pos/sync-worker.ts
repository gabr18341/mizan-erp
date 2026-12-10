// The upload loop (TRD 04 §5): the outbox in its order as ONE ordered `docs` list (protocol.buildSyncBatch; the server replays it as it
// happened, E3-C1), at most 50 documents and SYNC_MAX_BYTES per request (E3-I2), the same request again after a network failure
// (pos_sync is idempotent by client_uuid), exponential backoff with jitter, retry_after on RATE_LIMITED, and a stop on answers no
// retry fixes. One upload at a time across tabs (sync-lock, E3-I1). A request the server cannot take whole (statement timeout,
// a body the transport refused, an envelope error) is halved down to one document; a document that can never be sent is parked on
// the device with a visible reason instead of blocking the queue (E3-I2, M15). A page older than the server's build (a stale
// server-action id after a deploy) is reported as such, never as "offline" (fix wave 3 item 9).
// The transport is injected (the POS page passes syncPosBatchAction), so this module never imports server code.
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { applySyncResults, parkOutbox, pendingOutbox } from "./local-repository";
import type { OutboxRow, PosDb } from "./local-repository";
import { buildSyncBatch, docBytes, isSynced, matchResults, reviewCodesOf, STOP_CODES, SYNC_MAX_BYTES, SYNC_MAX_DOCS, takeBatch } from "./protocol";
import type { SyncBatch, SyncResponse } from "./protocol";
import type { SyncLock } from "./sync-lock";

/** kept for the callers that size things by it */
export const BATCH_SIZE = SYNC_MAX_DOCS;
const MAX_ATTEMPTS = 8;
/** UNKNOWN answers retried as they are before the request is made smaller */
const UNKNOWN_RETRIES = 3;
/** a document the server leaves unanswered this many times is parked */
const NO_RESULT_PARK = 3;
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
  /** parked on the device this run */
  parked: number;
  /** a whole-request answer no retry fixes (protocol.STOP_CODES) */
  stopped?: string;
  offline?: boolean;
  /** the page is older than the server's build: reload to upload */
  stale?: boolean;
  /** another tab (or run) is uploading */
  busy?: boolean;
  /** the request failed for a reason a later run may not have (a timeout of a single document, a server error) */
  failed?: string;
};

export type SyncWorkerDeps = {
  db: PosDb;
  send: (batch: SyncBatch) => Promise<ActionResult<SyncResponse>>;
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
  | { kind: "park_line"; line: number }
  | { kind: "shrink"; code: string; attempts: number };

const isTimeout = (r: { code: string; detail?: unknown }) =>
  r.code === "UNKNOWN" && (r.detail as { reason?: unknown } | undefined)?.reason === TIMEOUT_DETAIL.reason;

/** the document of an envelope error (VALIDATION_FAILED {errors:[{field:'docs', line, code}]}), 1-based; null = not one document's */
function envelopeLine(detail: unknown): number | null {
  const errors = (detail as { errors?: { field?: unknown; line?: unknown }[] } | undefined)?.errors;
  const e = Array.isArray(errors) ? errors.find((x) => x?.field === "docs" && Number.isInteger(x.line)) : undefined;
  return e ? Number(e.line) : null;
}

export function createSyncWorker({
  db, send, sleep = (ms) => new Promise((r) => setTimeout(r, ms)), random = Math.random, now = () => new Date(), lock,
  isOnline = () => typeof navigator === "undefined" || navigator.onLine !== false, maxBytes = SYNC_MAX_BYTES,
}: SyncWorkerDeps) {
  let running: Promise<SyncSummary> | null = null;
  /** the request size this worker uses now: halved on a request the server could not take, doubled back after a success */
  let limit = SYNC_MAX_DOCS;

  async function sendOnce(rows: OutboxRow[]): Promise<Sent> {
    const batch = buildSyncBatch(rows);
    for (let attempt = 1; ; attempt++) {
      let r: ActionResult<SyncResponse>;
      try {
        r = await send(batch);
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
      if (r.code === "RATE_LIMITED") {
        if (attempt >= MAX_ATTEMPTS) return { kind: "offline" };
        const after = Number((r.detail as { retry_after?: unknown } | undefined)?.retry_after);
        await sleep(Number.isFinite(after) && after > 0 ? after * 1000 : backoffMs(attempt, random));
        continue;
      }
      if (STOP_CODES.has(r.code)) return { kind: "stop", code: r.code };
      if (r.code === "VALIDATION_FAILED") {
        const line = envelopeLine(r.detail);
        return line !== null && line >= 1 && line <= rows.length ? { kind: "park_line", line } : { kind: "shrink", code: "ENVELOPE", attempts: attempt };
      }
      // a 15 s statement timeout rolled the whole request back: it is safe to resend, smaller
      if (isTimeout(r)) return { kind: "shrink", code: "TIMEOUT", attempts: attempt };
      if (attempt < UNKNOWN_RETRIES) {
        await sleep(backoffMs(attempt, random));
        continue;
      }
      return { kind: "shrink", code: r.code, attempts: attempt };
    }
  }

  async function runOnce(renew: () => Promise<void>): Promise<SyncSummary> {
    const out: SyncSummary = { posted: 0, rejected: 0, review: 0, parked: 0 };
    /** within a run, a request never grows back to a size the server could not take */
    let ceiling = SYNC_MAX_DOCS;
    for (;;) {
      await renew();
      const head = await pendingOutbox(db, SYNC_MAX_DOCS);
      if (head.length === 0) return out;
      // a document larger than any request can carry is never sent (it would block the queue for good)
      if (docBytes(head[0]) > maxBytes) {
        await parkOutbox(db, [head[0].key], "TOO_LARGE");
        out.parked += 1;
        continue;
      }
      const rows = takeBatch(head, limit, maxBytes);
      const sent = await sendOnce(rows);
      if (sent.kind === "stale") return { ...out, stale: true };
      if (sent.kind === "offline") return { ...out, offline: true };
      if (sent.kind === "stop") return { ...out, stopped: sent.code };
      if (sent.kind === "park_line") {
        await parkOutbox(db, [rows[sent.line - 1].key], "ENVELOPE_INVALID");
        out.parked += 1;
        continue;
      }
      if (sent.kind === "shrink") {
        ceiling = Math.max(1, Math.min(ceiling, rows.length - 1));
        if (rows.length > 1) {
          limit = Math.max(1, Math.floor(rows.length / 2));
          continue;
        }
        limit = 1;
        if (sent.code === "ENVELOPE") {
          await parkOutbox(db, [rows[0].key], "ENVELOPE_INVALID");
          out.parked += 1;
          continue;
        }
        // one document still fails: count it and stop this run (a server outage must not park the whole queue one by one)
        await db.outbox.update(rows[0].key, { attempts: rows[0].attempts + sent.attempts, lastError: sent.code });
        return { ...out, failed: sent.code };
      }

      const matched = matchResults(rows, sent.res);
      await applySyncResults(db, matched, sent.res.server_time || now().toISOString());
      for (const { result } of matched) {
        if (isSynced(result.status)) {
          out.posted += 1;
          if (reviewCodesOf(result).length > 0) out.review += 1;
        } else out.rejected += 1;
      }
      limit = Math.min(ceiling, limit * 2);
      // a document the server did not answer for: count it; after a few runs park it, so it never holds the queue (E3-M15)
      const answered = new Set(matched.map((m) => m.row.key));
      const missing = rows.filter((r) => !answered.has(r.key));
      if (missing.length > 0) {
        const park = missing.filter((r) => r.attempts + 1 >= NO_RESULT_PARK);
        await db.outbox.bulkUpdate(missing.filter((r) => !park.includes(r))
          .map((r) => ({ key: r.key, changes: { attempts: r.attempts + 1, lastError: "NO_RESULT" } })));
        if (park.length > 0) await parkOutbox(db, park.map((r) => r.key), "NO_RESULT");
        out.parked += park.length;
        return out;
      }
    }
  }

  return {
    run(): Promise<SyncSummary> {
      if (!running) {
        const go = lock
          ? lock((renew) => runOnce(renew)).then((r) => r ?? { posted: 0, rejected: 0, review: 0, parked: 0, busy: true })
          : runOnce(async () => {});
        running = go.finally(() => {
          running = null;
        });
      }
      return running;
    },
  };
}

export type SyncWorker = ReturnType<typeof createSyncWorker>;
