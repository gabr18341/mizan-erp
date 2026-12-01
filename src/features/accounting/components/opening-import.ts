// Opening balances in batches (T002 follow-up B). Browser-safe (no zod, no server code): the screen drives the import
// one server action per batch so it can show «الدفعة 2 من 5» and resume after an interruption.
//
// The RPCs take {import_id, batch_no, batch_count, rows}: every batch is its own entry, batches are applied in order,
// and a batch sent again with the same rows returns the first result (replayed) -- so a lost response is retried with
// the same import_id and batch_no without any risk of posting twice.
import Decimal from "decimal.js";

/** Rows per batch: below the engine's 1000 lines per entry, leaving room for the 3214 balancing lines. */
export const OPENING_BATCH_SIZE = 900;
/** The RPC accepts at most 50 batches per import. */
export const OPENING_MAX_BATCHES = 50;

export type RowError = { row: number; field: string; code: string };

export type OpeningBatch<R> = { batchNo: number; offset: number; rows: R[] };

export type OpeningPlan<R> = {
  importId: string;
  batchCount: number;
  batchSize: number;
  /** Identifies the rows (and their order) so an interrupted import can be found again after a reload. */
  fingerprint: string;
  batches: OpeningBatch<R>[];
};

export type BatchPayload<R> = { importId: string; batchNo: number; batchCount: number; rows: R[] };

/** What a server action answers (structurally ActionResult). */
export type BatchResult = { ok: true; data: unknown; warnings?: { code: string; detail?: unknown }[] }
  | { ok: false; code: string; detail?: unknown };

/** A server action for one batch. It may throw (network) or resolve undefined (useActionForm's "request failed"). */
export type BatchCall<R> = (payload: BatchPayload<R>) => Promise<BatchResult | undefined>;

/** FNV-1a (32 bit) over the JSON of the rows, plus their count: a cheap, stable fingerprint (not a security hash). */
export function fingerprintRows(rows: unknown[]): string {
  const text = JSON.stringify(rows);
  let h = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return `${rows.length}-${h.toString(16).padStart(8, "0")}`;
}

/** Splits the rows into batches of at most `batchSize` (one batch for short lists: a single code path). */
export function planOpeningImport<R>(rows: R[], opts: { batchSize?: number; importId?: string } = {}): OpeningPlan<R> {
  const batchSize = Math.max(1, Math.floor(opts.batchSize ?? OPENING_BATCH_SIZE));
  const batches: OpeningBatch<R>[] = [];
  for (let offset = 0; offset < rows.length; offset += batchSize) {
    batches.push({ batchNo: batches.length + 1, offset, rows: rows.slice(offset, offset + batchSize) });
  }
  return {
    importId: opts.importId ?? crypto.randomUUID(),
    batchCount: batches.length,
    batchSize,
    fingerprint: fingerprintRows(rows),
    batches,
  };
}

const payloadOf = <R>(plan: OpeningPlan<R>, b: OpeningBatch<R>): BatchPayload<R> =>
  ({ importId: plan.importId, batchNo: b.batchNo, batchCount: plan.batchCount, rows: b.rows });

type Detail = { errors?: { row?: number; field: string; code: string; expected?: number }[] } | undefined;

/**
 * Row numbers of a batch (1-based inside the batch, as the RPC reports them) become numbers over the whole list.
 * Client-side zod paths ("rows.<i>.<field>", 0-based in the batch) are mapped the same way. Errors without a row stay.
 */
export function mapBatchErrors(offset: number, detail: unknown): { rowErrors: RowError[]; other: { field: string; code: string }[] } {
  const rowErrors: RowError[] = [];
  const other: { field: string; code: string }[] = [];
  for (const e of (detail as Detail)?.errors ?? []) {
    const zod = /^rows\.(\d+)\.(\w+)$/.exec(e.field);
    if (e.row !== undefined) rowErrors.push({ row: offset + e.row, field: e.field, code: e.code });
    else if (zod) rowErrors.push({ row: offset + Number(zod[1]) + 1, field: zod[2], code: e.code === "custom" ? "invalid" : e.code });
    else other.push({ field: e.field, code: e.code });
  }
  return { rowErrors, other };
}

export type ValidateOutcome =
  | { ok: true; difference: string; alreadyApplied: boolean; warnings: OpeningWarningData[]; resumeFrom: number }
  | { ok: false; rowErrors: RowError[]; failure?: BatchResult; alreadyApplied: boolean };

export type OpeningWarningData = { code: string; balance?: string; side?: "debit" | "credit" };

type ValidateData = {
  valid: boolean; errors: { row?: number; field: string; code: string }[]; difference?: number | string | null;
  already_applied?: boolean; warnings?: OpeningWarningData[];
  import?: { applied?: number; state?: string; opening_balance?: number | string };
};

/**
 * Validates EVERY batch before anything is applied. Row errors come back numbered over the whole list. A failed call
 * (not a row error) stops at once with that result. resumeFrom = the first batch the server has not applied yet
 * (1 for a new import; later when the same import id was interrupted). The 3214 warning (OPENING_NOT_ZERO) is the one
 * the import would leave once complete: the company's 3214 balance now minus the difference of every batch not yet
 * applied (the RPC sees one batch at a time, so the sum is done here).
 */
export async function validateOpeningPlan<R>(plan: OpeningPlan<R>, validate: BatchCall<R>): Promise<ValidateOutcome> {
  const rowErrors: RowError[] = [];
  let difference = new Decimal(0);
  let pending = new Decimal(0);
  let alreadyApplied = false;
  let lastWarnings: OpeningWarningData[] = [];
  let balanceNow: Decimal | null = null;
  let applied = 0;
  for (const b of plan.batches) {
    const res = await validate(payloadOf(plan, b));
    if (!res) return { ok: false, rowErrors, failure: { ok: false, code: "NETWORK" }, alreadyApplied };
    if (!res.ok) {
      const mapped = mapBatchErrors(b.offset, res.detail);
      if (res.code === "VALIDATION_FAILED" && mapped.rowErrors.length && !mapped.other.length) {
        rowErrors.push(...mapped.rowErrors);
        continue;
      }
      return { ok: false, rowErrors, failure: res, alreadyApplied };
    }
    const data = res.data as ValidateData;
    alreadyApplied ||= !!data.already_applied;
    if (!data.valid) {
      const mapped = mapBatchErrors(b.offset, { errors: data.errors });
      rowErrors.push(...mapped.rowErrors);
      if (mapped.other.length) {
        return { ok: false, rowErrors, failure: { ok: false, code: "VALIDATION_FAILED", detail: { errors: mapped.other } }, alreadyApplied };
      }
      continue;
    }
    if (b.batchNo === 1) applied = data.import?.applied ?? 0;
    if (balanceNow === null && data.import?.opening_balance !== undefined) balanceNow = new Decimal(String(data.import.opening_balance));
    const diff = new Decimal(String(data.difference ?? 0));
    difference = difference.plus(diff);
    if (b.batchNo > applied) pending = pending.plus(diff);
    if (b.batchNo === plan.batchCount) lastWarnings = data.warnings ?? [];
  }
  if (rowErrors.length || alreadyApplied) return { ok: false, rowErrors, alreadyApplied };
  let warnings = lastWarnings;
  if (balanceNow !== null) {
    const bal = balanceNow.minus(pending);
    warnings = bal.isZero() ? [] : [{ code: "OPENING_NOT_ZERO", balance: bal.toFixed(2), side: bal.isPositive() ? "debit" : "credit" }];
  }
  return { ok: true, difference: difference.toFixed(2), alreadyApplied, warnings, resumeFrom: Math.min(applied + 1, plan.batchCount + 1) };
}

/** The server no longer accepts this import id as ours (changed rows or split, undone, another user's). */
export function isImportConflict(r: BatchResult | undefined): boolean {
  return !!r && !r.ok && !!(r.detail as Detail)?.errors
    ?.some((e) => (e.field === "import_id" || e.field === "batch_count") && e.code === "conflict");
}

/**
 * «افحص»: plans the rows (resuming the import saved in this browser when the rows are the same) and validates every
 * batch. When the server answers `conflict` for a saved import id -- the owner undid it, or it belongs to another user
 * of this browser, or its split changed -- the saved import is forgotten and the rows are checked again as a NEW import.
 */
export async function checkOpeningImport<R>(companyId: string, rows: R[], batchSize: number, validate: BatchCall<R>):
  Promise<{ plan: OpeningPlan<R>; resumed: SavedImport | null; outcome: ValidateOutcome }> {
  const first = planFor(companyId, rows, batchSize);
  const outcome = await validateOpeningPlan(first.plan, validate);
  if (first.resumed && !outcome.ok && isImportConflict(outcome.failure)) {
    saveImport(companyId, null);
    const plan = planOpeningImport(rows, { batchSize });
    return { plan, resumed: null, outcome: await validateOpeningPlan(plan, validate) };
  }
  return { ...first, outcome };
}

/**
 * Rows are locked whenever the import stopped: «تابع الاستيراد» sends the batches exactly as checked (same import id,
 * same rows), so an edit there would be silently ignored. This holds at batch 1 too: after a lost answer the server may
 * have saved batch 1, and only the same rows replay it safely. Changing rows then needs the owner's undo (or, when the
 * server answered that nothing was saved, the screen goes back to editing on its own, see stopAfterFailure).
 */
export const rowsLocked = (phase: { kind: string }): boolean => phase.kind === "stopped";

/**
 * How an apply that stopped is shown. `stopped` (rows locked, «تابع الاستيراد») unless the server ANSWERED with an error
 * at batch 1: a definite error rolls the batch back and a replay would have been answered with the first result, so
 * nothing of this import is in the books and the user goes back to editing the rows (`edit`).
 */
export function stopAfterFailure(out: { nextBatch: number; failure?: BatchResult }): "stopped" | "edit" {
  return out.nextBatch === 1 && !!out.failure && !out.failure.ok ? "edit" : "stopped";
}

export type ApplyOutcome =
  | { status: "done"; last: BatchResult & { ok: true }; applied: number }
  /** Stopped before `nextBatch`; batches before it are in the books. `failure` = the last answer (undefined = no answer). */
  | { status: "stopped"; nextBatch: number; applied: number; failure?: BatchResult; rowErrors: RowError[] };

/**
 * Applies the batches in order from `from` (1-based). A call that throws or gets no answer is retried with the same
 * import id and batch number (`retries` more times): the server replays a batch it already posted. Any other failure
 * stops the import; the caller keeps the plan and resumes later from `nextBatch`.
 */
export async function applyOpeningBalances<R>(
  plan: OpeningPlan<R>,
  apply: BatchCall<R>,
  opts: { from?: number; retries?: number; onProgress?: (batchNo: number, batchCount: number) => void;
          onApplied?: (batchNo: number) => void; wait?: (ms: number) => Promise<void> } = {},
): Promise<ApplyOutcome> {
  const retries = opts.retries ?? 2;
  const wait = opts.wait ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  let i = Math.max(1, opts.from ?? 1);
  let last: (BatchResult & { ok: true }) | undefined;
  let jumped = false;
  while (i <= plan.batchCount) {
    const b = plan.batches[i - 1];
    opts.onProgress?.(b.batchNo, plan.batchCount);
    let res: BatchResult | undefined;
    for (let attempt = 0; attempt <= retries; attempt++) {
      try {
        res = await apply(payloadOf(plan, b));
      } catch {
        res = undefined;
      }
      if (res) break;
      if (attempt < retries) await wait(1000 * (attempt + 1));
    }
    if (!res) return { status: "stopped", nextBatch: b.batchNo, applied: b.batchNo - 1, rowErrors: [] };
    if (!res.ok) {
      // The server knows better which batch comes next (e.g. a stale resume point): go there once.
      const expected = (res.detail as Detail)?.errors?.find((e) => e.code === "out_of_order")?.expected;
      if (!jumped && expected && expected >= 1 && expected <= plan.batchCount && expected !== b.batchNo) {
        jumped = true;
        i = expected;
        continue;
      }
      return { status: "stopped", nextBatch: b.batchNo, applied: b.batchNo - 1, failure: res,
               rowErrors: mapBatchErrors(b.offset, res.detail).rowErrors };
    }
    last = res;
    opts.onApplied?.(b.batchNo);
    i++;
  }
  if (!last) return { status: "stopped", nextBatch: plan.batchCount + 1, applied: plan.batchCount, rowErrors: [] };
  return { status: "done", last, applied: plan.batchCount };
}

// ------------------------------------------------------------------ resume after a reload (localStorage)

export type SavedImport = { importId: string; fingerprint: string; batchSize: number; batchCount: number; applied: number };

const storageKey = (companyId: string) => `mizan:opening-import:${companyId}`;

/** The interrupted import of this company in this browser, if any. Never throws (private mode, quota, bad JSON). */
export function loadSavedImport(companyId: string): SavedImport | null {
  try {
    const raw = globalThis.localStorage?.getItem(storageKey(companyId));
    if (!raw) return null;
    const v = JSON.parse(raw) as Partial<SavedImport>;
    if (typeof v.importId !== "string" || typeof v.fingerprint !== "string" || typeof v.batchSize !== "number"
        || typeof v.batchCount !== "number" || typeof v.applied !== "number") return null;
    return v as SavedImport;
  } catch {
    return null;
  }
}

export function saveImport(companyId: string, v: SavedImport | null): void {
  try {
    if (v) globalThis.localStorage?.setItem(storageKey(companyId), JSON.stringify(v));
    else globalThis.localStorage?.removeItem(storageKey(companyId));
  } catch {
    // storage unavailable: resuming after a reload is a convenience only
  }
}

/**
 * The plan to use for these rows: the saved interrupted import when the rows are the same (same fingerprint), so its
 * import id and batch boundaries are kept; otherwise a new import.
 */
export function planFor<R>(companyId: string, rows: R[], batchSize?: number): { plan: OpeningPlan<R>; resumed: SavedImport | null } {
  const saved = loadSavedImport(companyId);
  const fresh = planOpeningImport(rows, { batchSize });
  if (saved && saved.fingerprint === fresh.fingerprint) {
    const plan = planOpeningImport(rows, { batchSize: saved.batchSize, importId: saved.importId });
    if (plan.batchCount === saved.batchCount) return { plan, resumed: saved };
  }
  return { plan: fresh, resumed: null };
}
