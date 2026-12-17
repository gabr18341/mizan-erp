// The «افحص» step of the opening balances import (validateOpeningPlan, checkOpeningImport), split from opening-import.ts so
// decimal.js (the difference and the 3214 balance are summed here) is not in the opening screen's first load: OpeningBalances
// imports this module only when «افحص» is pressed (review C1, bundle budget). Browser-safe, no server code.
import Decimal from "decimal.js";
import { isImportConflict, mapBatchErrors, payloadOf, planFor, saveImport } from "./opening-import";
import type { BatchCall, OpeningPlan, OpeningWarningData, RowError, SavedImport, ValidateOutcome } from "./opening-import";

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

/**
 * «افحص»: plans the rows (resuming the import saved in this browser when the rows are the same) and validates every
 * batch. When the server answers `conflict` for a SAVED import id, the import cannot be continued -- the owner undid it,
 * another user of this browser started it, or it began in an earlier fiscal year (then its first batches are posted in
 * that year, and a new import would post the whole opening again). It is never re-planned silently: the saved import is
 * forgotten and `blocked` is returned, so the screen asks the user to review the opening entries; the NEXT «افحص» then
 * plans a new import. A conflict without a saved import is reported as it is.
 */
export async function checkOpeningImport<R>(companyId: string, rows: R[], batchSize: number, validate: BatchCall<R>):
  Promise<{ plan: OpeningPlan<R>; resumed: SavedImport | null; outcome: ValidateOutcome; blocked: boolean }> {
  const first = planFor(companyId, rows, batchSize);
  const outcome = await validateOpeningPlan(first.plan, validate);
  if (first.resumed && !outcome.ok && isImportConflict(outcome.failure)) {
    saveImport(companyId, null);
    return { ...first, outcome, blocked: true };
  }
  return { ...first, outcome, blocked: false };
}
