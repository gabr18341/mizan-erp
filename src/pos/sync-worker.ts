// The upload loop (TRD 04 §5): the outbox in order, at most 50 documents per request, the same request again after a
// network failure (pos_sync is idempotent by client_uuid), exponential backoff with jitter, retry_after on RATE_LIMITED,
// and a stop on errors no retry can fix (the terminal was deactivated, the session ended...). One run at a time.
// The transport is injected (the POS page passes syncPosBatchAction), so this module never imports server code.
import type { ActionResult } from "@/lib/actions/result";
import { applySyncResults, pendingOutbox } from "./local-repository";
import type { OutboxRow, PosDb } from "./local-repository";
import type { PosBatch, PosCashMovementDoc, PosInvoice, PosShiftCloseDoc, PosShiftDoc, SyncResponse } from "./types";

export const BATCH_SIZE = 50;
const MAX_ATTEMPTS = 8;
const STOP_CODES = new Set(["TERMINAL_NOT_ACTIVE", "NOT_AUTHENTICATED", "NOT_A_MEMBER", "INSUFFICIENT_PERMISSION", "SUBSCRIPTION_READ_ONLY", "VALIDATION_FAILED"]);

/** 2 s, 4 s, 8 s ... capped at 5 minutes, ±20% jitter (random() = 0.5 is none). */
export function backoffMs(attempt: number, random: () => number = Math.random): number {
  const base = Math.min(2000 * 2 ** (Math.max(1, attempt) - 1), 300_000);
  return Math.round(base * (0.8 + 0.4 * random()));
}

export type SyncSummary = { posted: number; rejected: number; stopped?: string; offline?: boolean };

export type SyncWorkerDeps = {
  db: PosDb;
  send: (batch: PosBatch) => Promise<ActionResult<SyncResponse>>;
  sleep?: (ms: number) => Promise<void>;
  random?: () => number;
  now?: () => Date;
};

function toBatch(rows: OutboxRow[]): PosBatch {
  const b: Required<PosBatch> = { shifts: [], cash_movements: [], invoices: [], shift_closes: [] };
  for (const r of rows) {
    if (r.kind === "shift") b.shifts.push(r.doc as PosShiftDoc);
    else if (r.kind === "cash_movement") b.cash_movements.push(r.doc as PosCashMovementDoc);
    else if (r.kind === "invoice") b.invoices.push(r.doc as PosInvoice);
    else b.shift_closes.push(r.doc as PosShiftCloseDoc);
  }
  return Object.fromEntries(Object.entries(b).filter(([, v]) => v.length > 0)) as PosBatch;
}

/** The result key of a shift close is the shift's client_uuid; its outbox key is "close:<uuid>". */
const resultKey = (r: OutboxRow) => (r.kind === "shift_close" ? `close:${(r.doc as PosShiftCloseDoc).shift_client_uuid}` : r.key);

export function createSyncWorker({ db, send, sleep = (ms) => new Promise((r) => setTimeout(r, ms)), random = Math.random, now = () => new Date() }: SyncWorkerDeps) {
  let running: Promise<SyncSummary> | null = null;

  async function runOnce(): Promise<SyncSummary> {
    const out: SyncSummary = { posted: 0, rejected: 0 };
    for (;;) {
      const rows = await pendingOutbox(db, BATCH_SIZE);
      if (rows.length === 0) return out;
      const batch = toBatch(rows);
      let attempt = 0;
      let res: ActionResult<SyncResponse> | null = null;
      while (!res) {
        attempt += 1;
        try {
          const r = await send(batch);
          if (!r.ok && r.code === "RATE_LIMITED") {
            const after = Number((r.detail as { retry_after?: unknown } | undefined)?.retry_after);
            await sleep(Number.isFinite(after) && after > 0 ? after * 1000 : backoffMs(attempt, random));
            if (attempt >= MAX_ATTEMPTS) return { ...out, offline: true };
            continue;
          }
          if (!r.ok && !STOP_CODES.has(r.code) && attempt < MAX_ATTEMPTS) {
            await sleep(backoffMs(attempt, random));
            continue;
          }
          res = r;
        } catch {
          // a network failure: the same request again later (nothing changed on the device)
          if (attempt >= MAX_ATTEMPTS) return { ...out, offline: true };
          await sleep(backoffMs(attempt, random));
        }
      }
      if (!res.ok) {
        await db.outbox.bulkUpdate(rows.map((r) => ({ key: r.key, changes: { attempts: r.attempts + attempt, lastError: res.code } })));
        return { ...out, stopped: res.code };
      }
      // shift-close results come back under the shift's client_uuid
      // (when the shift and its close travel together the uuid comes twice: the first answer is the shift's)
      const byShift = new Map(rows.filter((r) => r.kind === "shift_close").map((r) => [(r.doc as PosShiftCloseDoc).shift_client_uuid, r.key]));
      const shiftsLeft = new Set(rows.filter((r) => r.kind === "shift").map((r) => r.key));
      const results = res.data.results.map((x) => {
        if (shiftsLeft.delete(x.client_uuid)) return x;
        const close = byShift.get(x.client_uuid);
        return close ? { ...x, client_uuid: close } : x;
      });
      await applySyncResults(db, results, now().toISOString());
      for (const x of results) {
        if (x.status === "posted" || x.status === "duplicate") out.posted += 1;
        else out.rejected += 1;
      }
      // a document the server did not answer for would loop forever: count the attempt and stop this run
      const answered = new Set(results.map((x) => x.client_uuid));
      const missing = rows.filter((r) => !answered.has(resultKey(r)));
      if (missing.length > 0) {
        await db.outbox.bulkUpdate(missing.map((r) => ({ key: r.key, changes: { attempts: r.attempts + 1, lastError: "NO_RESULT" } })));
        return out;
      }
    }
  }

  return {
    run(): Promise<SyncSummary> {
      if (!running) running = runOnce().finally(() => { running = null; });
      return running;
    },
  };
}

export type SyncWorker = ReturnType<typeof createSyncWorker>;
