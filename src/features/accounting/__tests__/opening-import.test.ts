import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  DEFINITE_REFUSALS,
  OPENING_BATCH_SIZE,
  applyOpeningBalances,
  findPreviousIncomplete,
  incompletePreviousOf,
  undoNotice,
  undoAnnouncement,
  undoOutcome,
  undoRefusal,
  conflictBlocksResume,
  isImportConflict,
  rowsLocked,
  fingerprintRows,
  loadSavedImport,
  mapBatchErrors,
  planFor,
  planOpeningImport,
  saveImport,
  settleStop,
  stopAfterFailure,
  stopCause,
} from "../components/opening-import";
import { checkOpeningImport, validateOpeningPlan } from "../components/opening-check";
import type { BatchCall, BatchPayload, BatchResult } from "../components/opening-import";

type R = { accountCode: string; debit?: string };
const rows = (n: number): R[] => Array.from({ length: n }, (_, i) => ({ accountCode: "1111", debit: String(i + 1) }));
const IMPORT = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const okRes = (data: unknown): BatchResult => ({ ok: true, data, warnings: [] });
const noWait = async () => {};

describe("planOpeningImport", () => {
  it("splits into batches of at most 900 rows with one import id", () => {
    const p = planOpeningImport(rows(1801), { importId: IMPORT });
    expect(OPENING_BATCH_SIZE).toBe(900);
    expect(p.batchCount).toBe(3);
    expect(p.batches.map((b) => [b.batchNo, b.offset, b.rows.length])).toEqual([[1, 0, 900], [2, 900, 900], [3, 1800, 1]]);
    expect(p.importId).toBe(IMPORT);
  });

  it("a short list is one batch (same code path); a fresh import id each time", () => {
    const a = planOpeningImport(rows(3));
    const b = planOpeningImport(rows(3));
    expect(a.batchCount).toBe(1);
    expect(a.importId).toMatch(/^[0-9a-f-]{36}$/);
    expect(a.importId).not.toBe(b.importId);
    expect(a.fingerprint).toBe(b.fingerprint);
  });

  it("honours a smaller batch size (tests)", () => {
    expect(planOpeningImport(rows(5), { batchSize: 2 }).batches.map((b) => b.rows.length)).toEqual([2, 2, 1]);
  });

  it("the fingerprint changes with any row or the order", () => {
    const base = fingerprintRows(rows(4));
    expect(fingerprintRows(rows(4))).toBe(base);
    expect(fingerprintRows([...rows(4)].reverse())).not.toBe(base);
    expect(fingerprintRows(rows(5))).not.toBe(base);
  });
});

describe("mapBatchErrors", () => {
  it("maps server rows (1-based in the batch) and zod paths (0-based) to rows of the whole list", () => {
    const m = mapBatchErrors(900, { errors: [
      { row: 1, field: "account", code: "not_found" },
      { field: "rows.4.debit", code: "custom" },
      { field: "rows", code: "too_many_lines" },
    ] });
    expect(m.rowErrors).toEqual([
      { row: 901, field: "account", code: "not_found" },
      { row: 905, field: "debit", code: "invalid" },
    ]);
    expect(m.other).toEqual([{ field: "rows", code: "too_many_lines" }]);
  });
});

describe("validateOpeningPlan", () => {
  it("validates EVERY batch and reports all row errors with their original numbers", async () => {
    const plan = planOpeningImport(rows(5), { batchSize: 2, importId: IMPORT });
    const validate = vi.fn<BatchCall<R>>(async (p: BatchPayload<R>) =>
      p.batchNo === 1 ? okRes({ valid: true, errors: [], difference: 3 })
        : okRes({ valid: false, errors: [{ row: 2, field: "account", code: "not_found" }] }));
    const out = await validateOpeningPlan(plan, validate);
    expect(validate).toHaveBeenCalledTimes(3);
    expect(validate.mock.calls.map((c) => [c[0].importId, c[0].batchNo, c[0].batchCount, c[0].rows.length]))
      .toEqual([[IMPORT, 1, 3, 2], [IMPORT, 2, 3, 2], [IMPORT, 3, 3, 1]]);
    expect(out).toEqual({ ok: false, alreadyApplied: false, rowErrors: [
      { row: 4, field: "account", code: "not_found" }, { row: 6, field: "account", code: "not_found" }] });
  });

  it("sums the difference over the batches and keeps the last batch's warnings when no balance is given", async () => {
    const plan = planOpeningImport(rows(4), { batchSize: 2 });
    const out = await validateOpeningPlan(plan, async (p) => okRes({
      valid: true, errors: [], difference: p.batchNo === 1 ? "100.10" : -0.1,
      warnings: p.batchNo === 2 ? [{ code: "OPENING_NOT_ZERO" }] : [], import: { applied: 1 } }));
    expect(out).toEqual({ ok: true, difference: "100.00", alreadyApplied: false, warnings: [{ code: "OPENING_NOT_ZERO" }], resumeFrom: 2 });
  });

  it("the 3214 warning of a multi-batch import is computed over ALL batches (balance now - pending differences)", async () => {
    const plan = planOpeningImport(rows(6), { batchSize: 2 });
    const diffs = [1000, -400, -300];
    // a new import: nothing applied, 3214 at zero => would-be -300 (credit)
    let out = await validateOpeningPlan(plan, async (p) => okRes({
      valid: true, errors: [], difference: diffs[p.batchNo - 1], warnings: [], import: { applied: 0, opening_balance: 0 } }));
    expect(out).toMatchObject({ ok: true, difference: "300.00", warnings: [{ code: "OPENING_NOT_ZERO", balance: "-300.00", side: "credit" }] });
    // resumed after batch 1: 3214 already holds -1000, only batches 2 and 3 are pending
    out = await validateOpeningPlan(plan, async (p) => okRes({
      valid: true, errors: [], difference: diffs[p.batchNo - 1], warnings: [], import: { applied: 1, opening_balance: -1000 } }));
    expect(out).toMatchObject({ ok: true, resumeFrom: 2, warnings: [{ code: "OPENING_NOT_ZERO", balance: "-300.00" }] });
    // balanced rows: no warning
    out = await validateOpeningPlan(plan, async (p) => okRes({
      valid: true, errors: [], difference: [500, -200, -300][p.batchNo - 1], warnings: [], import: { applied: 0, opening_balance: 0 } }));
    expect(out).toMatchObject({ ok: true, warnings: [] });
  });

  it("stops on already_applied, on a non-row failure and on a lost call", async () => {
    const plan = planOpeningImport(rows(2), { batchSize: 1 });
    expect(await validateOpeningPlan(plan, async () => okRes({ valid: true, errors: [], already_applied: true })))
      .toMatchObject({ ok: false, alreadyApplied: true });
    const denied: BatchResult = { ok: false, code: "INSUFFICIENT_PERMISSION" };
    const call = vi.fn(async () => denied);
    expect(await validateOpeningPlan(plan, call)).toMatchObject({ ok: false, failure: denied });
    expect(call).toHaveBeenCalledTimes(1);
    expect(await validateOpeningPlan(plan, async () => undefined)).toMatchObject({ ok: false, failure: { code: "NETWORK" } });
  });

  it("client-side zod row errors of a batch are row errors too", async () => {
    const plan = planOpeningImport(rows(3), { batchSize: 2 });
    const out = await validateOpeningPlan(plan, async (p) => p.batchNo === 2
      ? { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "rows.0.debit", code: "invalid" }] } }
      : okRes({ valid: true, errors: [], difference: 0 }));
    expect(out).toMatchObject({ ok: false, rowErrors: [{ row: 3, field: "debit", code: "invalid" }] });
  });
});

describe("applyOpeningBalances", () => {
  it("applies the batches in order and reports progress", async () => {
    const plan = planOpeningImport(rows(5), { batchSize: 2 });
    const seen: string[] = [];
    const out = await applyOpeningBalances(plan, async (p) => { seen.push(`apply ${p.batchNo}`); return okRes({ number: `JV-${p.batchNo}` }); }, {
      onProgress: (n, of) => seen.push(`${n}/${of}`), onApplied: (n) => seen.push(`done ${n}`), wait: noWait });
    expect(seen).toEqual(["1/3", "apply 1", "done 1", "2/3", "apply 2", "done 2", "3/3", "apply 3", "done 3"]);
    expect(out).toMatchObject({ status: "done", applied: 3, last: { data: { number: "JV-3" } } });
  });

  it("retries a lost call with the SAME import id and batch number", async () => {
    const plan = planOpeningImport(rows(2), { batchSize: 1, importId: IMPORT });
    const sent: string[] = [];
    let n = 0;
    const out = await applyOpeningBalances(plan, async (p) => {
      sent.push(`${p.importId}#${p.batchNo}`);
      n++;
      if (n === 2) throw new Error("network");
      if (n === 3) return undefined;
      return okRes({ replayed: n === 4 });
    }, { wait: noWait });
    expect(sent).toEqual([`${IMPORT}#1`, `${IMPORT}#2`, `${IMPORT}#2`, `${IMPORT}#2`]);
    expect(out.status).toBe("done");
  });

  it("stops midway when the retries run out, saying which batch comes next", async () => {
    const plan = planOpeningImport(rows(3), { batchSize: 1 });
    const out = await applyOpeningBalances(plan, async (p) => (p.batchNo === 2 ? undefined : okRes({})), { retries: 1, wait: noWait });
    expect(out).toEqual({ status: "stopped", nextBatch: 2, applied: 1, rowErrors: [] });
  });

  it("resumes from a later batch", async () => {
    const plan = planOpeningImport(rows(3), { batchSize: 1 });
    const call = vi.fn(async () => okRes({}));
    await applyOpeningBalances(plan, call, { from: 3, wait: noWait });
    expect(call.mock.calls.map((c) => (c as unknown as [BatchPayload<R>])[0].batchNo)).toEqual([3]);
  });

  it("follows the server's expected batch once on out_of_order, and stops on other failures with row numbers", async () => {
    const plan = planOpeningImport(rows(4), { batchSize: 2 });
    const order: number[] = [];
    const out = await applyOpeningBalances(plan, async (p) => {
      order.push(p.batchNo);
      if (p.batchNo === 2 && order.length === 1) {
        return { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "batch_no", code: "out_of_order", expected: 1 }] } };
      }
      if (p.batchNo === 2) return { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ row: 1, field: "account", code: "inactive" }] } };
      return okRes({});
    }, { from: 2, wait: noWait });
    expect(order).toEqual([2, 1, 2]);
    expect(out).toMatchObject({ status: "stopped", nextBatch: 2, applied: 1, rowErrors: [{ row: 3, field: "account", code: "inactive" }] });
  });
});

describe("saved import (localStorage)", () => {
  const C = "11111111-1111-4111-8111-111111111111";
  let store: Record<string, string>;
  beforeEach(() => {
    store = {};
    vi.stubGlobal("localStorage", {
      getItem: (k: string) => store[k] ?? null,
      setItem: (k: string, v: string) => { store[k] = v; },
      removeItem: (k: string) => { delete store[k]; },
    });
  });
  afterEach(() => vi.unstubAllGlobals());

  it("the same rows resume the saved import (same id and boundaries); other rows start a new one", () => {
    const list = rows(5);
    const first = planOpeningImport(list, { batchSize: 2 });
    saveImport(C, { importId: first.importId, fingerprint: first.fingerprint, batchSize: 2, batchCount: 3, applied: 1 });
    const again = planFor(C, list, 900);
    expect(again.plan.importId).toBe(first.importId);
    expect(again.plan.batchCount).toBe(3);
    expect(again.resumed?.applied).toBe(1);
    const other = planFor(C, rows(6), 900);
    expect(other.plan.importId).not.toBe(first.importId);
    expect(other.resumed).toBeNull();
    saveImport(C, null);
    expect(loadSavedImport(C)).toBeNull();
  });

  it("never throws when storage is broken or holds junk", () => {
    store["mizan:opening-import:" + C] = "{not json";
    expect(loadSavedImport(C)).toBeNull();
    vi.stubGlobal("localStorage", { getItem: () => { throw new Error("denied"); }, setItem: () => { throw new Error("quota"); }, removeItem: () => {} });
    expect(loadSavedImport(C)).toBeNull();
    expect(() => saveImport(C, { importId: "x", fingerprint: "f", batchSize: 1, batchCount: 1, applied: 0 })).not.toThrow();
  });
});

describe("checkOpeningImport (I1: a saved import the server no longer accepts)", () => {
  const C = "11111111-1111-4111-8111-111111111111";
  let store: Record<string, string>;
  beforeEach(() => {
    store = {};
    vi.stubGlobal("localStorage", {
      getItem: (k: string) => store[k] ?? null,
      setItem: (k: string, v: string) => { store[k] = v; },
      removeItem: (k: string) => { delete store[k]; },
    });
  });
  afterEach(() => vi.unstubAllGlobals());

  const conflict = (field: string): BatchResult =>
    okRes({ valid: false, errors: [{ field, code: "conflict" }], import: { applied: 1, state: "replay" } });
  const fresh = okRes({ valid: true, errors: [], difference: 0, import: { applied: 0, opening_balance: 0 } });

  it.each([
    ["the owner undid it (import_id conflict)", "import_id"],
    ["another user of this browser started it (import_id conflict)", "import_id"],
    ["it began in an earlier fiscal year (import_id conflict)", "import_id"],
    ["the split changed (batch_count conflict)", "batch_count"],
  ])("I1 %s: BLOCKED -- forgotten, never silently re-planned or reported valid", async (_name, field) => {
    const list = rows(3);
    const old = planOpeningImport(list, { batchSize: 2 });
    saveImport(C, { importId: old.importId, fingerprint: old.fingerprint, batchSize: 2, batchCount: 2, applied: 1 });
    const seen: string[] = [];
    const out = await checkOpeningImport(C, list, 2, async (p) => {
      seen.push(p.importId);
      return p.importId === old.importId ? conflict(field) : fresh;
    });
    expect(out.blocked).toBe(true);
    expect(out.outcome.ok).toBe(false);                      // not «السطور سليمة»
    expect(new Set(seen)).toEqual(new Set([old.importId]));  // no new import id was validated
    expect(loadSavedImport(C)).toBeNull();
    // the NEXT «افحص» (after the user acknowledged) plans a new import
    const again = await checkOpeningImport(C, list, 2, async () => fresh);
    expect(again.blocked).toBe(false);
    expect(again.outcome.ok).toBe(true);
    expect(again.plan.importId).not.toBe(old.importId);
  });

  it("a saved import the server still knows is resumed (same id)", async () => {
    const list = rows(3);
    const old = planOpeningImport(list, { batchSize: 2 });
    saveImport(C, { importId: old.importId, fingerprint: old.fingerprint, batchSize: 2, batchCount: 2, applied: 1 });
    const out = await checkOpeningImport(C, list, 900, async () =>
      okRes({ valid: true, errors: [], difference: 0, import: { applied: 1, opening_balance: 0 } }));
    expect(out.plan.importId).toBe(old.importId);
    expect(out.plan.batchCount).toBe(2);
    expect(out.outcome).toMatchObject({ ok: true, resumeFrom: 2 });
  });

  it("a conflict on a FRESH check (no saved import) keeps the round-1 behaviour: reported, not retried, not blocked", async () => {
    const call = vi.fn(async () => conflict("import_id"));
    const out = await checkOpeningImport(C, rows(2), 900, call);
    expect(call).toHaveBeenCalledTimes(1);
    expect(out.blocked).toBe(false);
    expect(out.outcome.ok).toBe(false);
    expect(isImportConflict((out.outcome as { failure?: BatchResult }).failure)).toBe(true);
  });
});

describe("rowsLocked / stopAfterFailure (I2, F1)", () => {
  it("locks the rows in EVERY stopped state, batch 1 included", () => {
    expect(rowsLocked({ kind: "stopped" })).toBe(true);
    for (const kind of ["idle", "checked", "done", "checking", "applying"]) expect(rowsLocked({ kind })).toBe(false);
  });

  it("a lost answer at batch 1 stops with rows locked, and «تابع الاستيراد» sends exactly the planned rows and id", async () => {
    const list = rows(3);
    const plan = planOpeningImport(list, { batchSize: 2, importId: IMPORT });
    const stopped = await applyOpeningBalances(plan, async () => undefined, { retries: 0, wait: noWait });
    expect(stopped).toMatchObject({ status: "stopped", nextBatch: 1, applied: 0 });
    if (stopped.status !== "stopped") throw new Error("expected a stop");
    // the server may have saved batch 1: the screen keeps the plan and locks the rows
    expect(stopAfterFailure(stopped)).toBe("stopped");
    expect(rowsLocked({ kind: "stopped", nextBatch: stopped.nextBatch } as { kind: string })).toBe(true);
    const sent: BatchPayload<R>[] = [];
    const out = await applyOpeningBalances(plan, async (p) => { sent.push(p); return okRes({ replayed: p.batchNo === 1 }); },
      { from: stopped.nextBatch, wait: noWait });
    expect(out.status).toBe("done");
    expect(sent.map((p) => [p.importId, p.batchNo, p.batchCount])).toEqual([[IMPORT, 1, 2], [IMPORT, 2, 2]]);
    expect(sent.flatMap((p) => p.rows)).toEqual(list);
  });

  it("a DEFINITE refusal at batch 1 goes back to editing; no answer or a stop after batch 1 never does", () => {
    const err: BatchResult = { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ row: 1, field: "account", code: "inactive" }] } };
    expect(stopAfterFailure({ nextBatch: 1, failure: err })).toBe("edit");
    expect(stopAfterFailure({ nextBatch: 1 })).toBe("stopped");
    expect(stopAfterFailure({ nextBatch: 2, failure: err })).toBe("stopped");
    expect(stopAfterFailure({ nextBatch: 2 })).toBe("stopped");
  });

  it.each([...DEFINITE_REFUSALS])("%s at batch 1 => edit (nothing of the import can be in the books)", (code) => {
    expect(stopAfterFailure({ nextBatch: 1, failure: { ok: false, code } })).toBe("edit");
    expect(stopAfterFailure({ nextBatch: 3, failure: { ok: false, code } })).toBe("stopped");
  });

  it("the allow-list is exactly the refusals raised AFTER the replay lookup (a saved batch 1 would be replayed)", () => {
    expect([...DEFINITE_REFUSALS].sort()).toEqual(["PERIOD_CLOSED", "UNBALANCED_ENTRY", "VALIDATION_FAILED"]);
  });

  it("an import conflict is never edit (it is its own resolution)", () => {
    const conflict: BatchResult = { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "import_id", code: "conflict" }] } };
    expect(stopAfterFailure({ nextBatch: 1, failure: conflict })).toBe("stopped");
  });

  it.each(["UNKNOWN", "NETWORK", "NOT_FOUND", "DOCUMENT_NOT_DRAFT", "SOMETHING_NEW", "DUPLICATE",
           "NOT_AUTHENTICATED", "NOT_A_MEMBER", "INSUFFICIENT_PERMISSION", "BRANCH_OUT_OF_SCOPE", "SUBSCRIPTION_READ_ONLY",
           "RATE_LIMITED"])(
    "%s at batch 1 => stopped (Postgres may have committed): rows locked, plan kept", (code) => {
      expect(stopAfterFailure({ nextBatch: 1, failure: { ok: false, code } })).toBe("stopped");
    });
});

describe("settleStop (F2)", () => {
  const C = "11111111-1111-4111-8111-111111111111";
  let store: Record<string, string>;
  beforeEach(() => {
    store = {};
    vi.stubGlobal("localStorage", {
      getItem: (k: string) => store[k] ?? null,
      setItem: (k: string, v: string) => { store[k] = v; },
      removeItem: (k: string) => { delete store[k]; },
    });
  });
  afterEach(() => vi.unstubAllGlobals());

  it("UNKNOWN at batch 1 (committed, answer lost on the way back): stopped, the saved import kept, the resume replays", async () => {
    const list = rows(3);
    const plan = planOpeningImport(list, { batchSize: 2, importId: IMPORT });
    saveImport(C, { importId: IMPORT, fingerprint: plan.fingerprint, batchSize: 2, batchCount: 2, applied: 0 });
    const stopped = await applyOpeningBalances(plan, async () => ({ ok: false, code: "UNKNOWN" }), { wait: noWait });
    if (stopped.status !== "stopped") throw new Error("expected a stop");
    expect(settleStop(C, stopped)).toBe("stopped");
    expect(loadSavedImport(C)?.importId).toBe(IMPORT);
    expect(rowsLocked({ kind: "stopped" })).toBe(true);
    // a reload with the same rows finds it again; «تابع الاستيراد» sends batch 1 again with the same id and rows
    expect(planFor(C, list, 900).plan.importId).toBe(IMPORT);
    const sent: BatchPayload<R>[] = [];
    const out = await applyOpeningBalances(plan, async (p) => { sent.push(p); return okRes({ replayed: p.batchNo === 1 }); },
      { from: stopped.nextBatch, wait: noWait });
    expect(out.status).toBe("done");
    expect(sent[0]).toEqual({ importId: IMPORT, batchNo: 1, batchCount: 2, rows: list.slice(0, 2) });
  });

  it.each([...DEFINITE_REFUSALS])("%s at batch 1: edit, the saved import forgotten", (code) => {
    saveImport(C, { importId: IMPORT, fingerprint: "f", batchSize: 2, batchCount: 2, applied: 0 });
    expect(settleStop(C, { nextBatch: 1, failure: { ok: false, code } })).toBe("edit");
    expect(loadSavedImport(C)).toBeNull();
  });

  it.each(["NOT_AUTHENTICATED", "NOT_A_MEMBER", "INSUFFICIENT_PERMISSION", "BRANCH_OUT_OF_SCOPE", "SUBSCRIPTION_READ_ONLY",
           "RATE_LIMITED", "UNKNOWN"])("%s at batch 1: stopped, the saved import KEPT (raised before the replay lookup)", (code) => {
    saveImport(C, { importId: IMPORT, fingerprint: "f", batchSize: 2, batchCount: 2, applied: 0 });
    expect(settleStop(C, { nextBatch: 1, failure: { ok: false, code } })).toBe("stopped");
    expect(loadSavedImport(C)?.importId).toBe(IMPORT);
  });

  it("conflict and DUPLICATE are their own resolutions and forget the saved import", () => {
    saveImport(C, { importId: IMPORT, fingerprint: "f", batchSize: 2, batchCount: 2, applied: 1 });
    expect(settleStop(C, { nextBatch: 2, failure: { ok: false, code: "VALIDATION_FAILED",
      detail: { errors: [{ field: "batch_count", code: "conflict" }] } } })).toBe("conflict");
    expect(loadSavedImport(C)).toBeNull();
    saveImport(C, { importId: IMPORT, fingerprint: "f", batchSize: 2, batchCount: 2, applied: 0 });
    expect(settleStop(C, { nextBatch: 1, failure: { ok: false, code: "DUPLICATE" } })).toBe("duplicate");
    expect(loadSavedImport(C)).toBeNull();
  });

  it.each([["RATE_LIMITED", "rateLimited"], ["NOT_AUTHENTICATED", "session"]] as const)(
    "F3: an unanswered attempt of batch 1 (committed, answer lost), then %s in the same run => stopped, plan and saved import kept",
    async (code, cause) => {
      const list = rows(3);
      const plan = planOpeningImport(list, { batchSize: 2, importId: IMPORT });
      saveImport(C, { importId: IMPORT, fingerprint: plan.fingerprint, batchSize: 2, batchCount: 2, applied: 0 });
      let n = 0;
      const out = await applyOpeningBalances(plan, async () => (++n === 1 ? undefined : { ok: false, code }), { wait: noWait });
      expect(n).toBe(2);
      if (out.status !== "stopped") throw new Error("expected a stop");
      expect(out).toMatchObject({ nextBatch: 1, failure: { code } });
      expect(settleStop(C, out)).toBe("stopped");
      expect(loadSavedImport(C)?.importId).toBe(IMPORT);
      expect(stopCause(out.failure)).toBe(cause);
    });

  it("F3: resume after a stop at batch 1 refused with NOT_AUTHENTICATED (session ended) => still stopped; the next resume replays", async () => {
    const list = rows(3);
    const plan = planOpeningImport(list, { batchSize: 2, importId: IMPORT });
    saveImport(C, { importId: IMPORT, fingerprint: plan.fingerprint, batchSize: 2, batchCount: 2, applied: 0 });
    const lost = await applyOpeningBalances(plan, async () => undefined, { retries: 0, wait: noWait });
    if (lost.status !== "stopped") throw new Error("expected a stop");
    expect(settleStop(C, lost)).toBe("stopped");
    const refused = await applyOpeningBalances(plan, async () => ({ ok: false, code: "NOT_AUTHENTICATED" }), { from: lost.nextBatch, wait: noWait });
    if (refused.status !== "stopped") throw new Error("expected a stop");
    expect(settleStop(C, refused)).toBe("stopped");
    expect(stopCause(refused.failure)).toBe("session");
    expect(loadSavedImport(C)?.importId).toBe(IMPORT);
    const sent: number[] = [];
    const done = await applyOpeningBalances(plan, async (p) => { sent.push(p.batchNo); return okRes({ replayed: p.batchNo === 1 }); },
      { from: refused.nextBatch, wait: noWait });
    expect(done.status).toBe("done");
    expect(sent).toEqual([1, 2]);
  });

  it("stopCause names the user-side causes only", () => {
    expect(stopCause({ ok: false, code: "SUBSCRIPTION_READ_ONLY" })).toBe("readOnly");
    for (const code of ["INSUFFICIENT_PERMISSION", "NOT_A_MEMBER", "BRANCH_OUT_OF_SCOPE"]) expect(stopCause({ ok: false, code })).toBe("permission");
    for (const code of ["UNKNOWN", "PERIOD_CLOSED", "VALIDATION_FAILED"]) expect(stopCause({ ok: false, code })).toBeNull();
    expect(stopCause(undefined)).toBeNull();
  });

  it("a definite refusal after batch 1 keeps the saved import (part is in the books)", () => {
    saveImport(C, { importId: IMPORT, fingerprint: "f", batchSize: 2, batchCount: 2, applied: 1 });
    expect(settleStop(C, { nextBatch: 2, failure: { ok: false, code: "PERIOD_CLOSED" } })).toBe("stopped");
    expect(loadSavedImport(C)?.importId).toBe(IMPORT);
  });
});

describe("conflictBlocksResume (I1)", () => {
  it("blocks a conflict while continuing an import; a fresh batch-1 conflict is the plain conflict", () => {
    expect(conflictBlocksResume({ resumed: true, from: 1, nextBatch: 1 })).toBe(true);
    expect(conflictBlocksResume({ resumed: false, from: 2, nextBatch: 2 })).toBe(true);
    expect(conflictBlocksResume({ resumed: false, from: 1, nextBatch: 2 })).toBe(true);
    expect(conflictBlocksResume({ resumed: false, from: 1, nextBatch: 1 })).toBe(false);
  });
});

describe("previous-year incomplete import (T002C)", () => {
  const Y24 = { id: "y24", startDate: "2025-01-01", endDate: "2025-12-31" };
  const Y25 = { id: "y25", startDate: "2026-01-01", endDate: "2026-12-31" };
  const TODAY = "2026-01-03";

  it("reads the refusal of validate / apply", () => {
    const r: BatchResult = { ok: false, code: "VALIDATION_FAILED", detail: { errors: [
      { field: "opening", code: "incomplete_previous_year", fiscal_year: "2025-01-01", applied: 2, batch_count: 5 }] } };
    expect(incompletePreviousOf(r)).toEqual({ fiscalYear: "2025-01-01", applied: 2, batchCount: 5 });
    expect(incompletePreviousOf({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "opening", code: "nothing_to_undo" }] } })).toBeNull();
    expect(incompletePreviousOf({ ok: false, code: "UNKNOWN" })).toBeNull();
    expect(incompletePreviousOf({ ok: true, data: {} })).toBeNull();
    expect(incompletePreviousOf(undefined)).toBeNull();
  });

  it("finds it from the active import rows: earlier year, fewer applied batches than batch_count", () => {
    const rows = [
      { importId: "a", fiscalYearId: "y24", batchCount: 5 }, { importId: "a", fiscalYearId: "y24", batchCount: 5 },
    ];
    expect(findPreviousIncomplete(rows, [Y24, Y25], TODAY)).toEqual({ fiscalYear: "2025-01-01", applied: 2, batchCount: 5 });
  });

  it("ignores a complete earlier import, an import of the current year and unknown years", () => {
    expect(findPreviousIncomplete([{ importId: "a", fiscalYearId: "y24", batchCount: 1 }], [Y24, Y25], TODAY)).toBeNull();
    expect(findPreviousIncomplete([{ importId: "b", fiscalYearId: "y25", batchCount: 3 }], [Y24, Y25], TODAY)).toBeNull();
    expect(findPreviousIncomplete([{ importId: "c", fiscalYearId: "zz", batchCount: 3 }], [Y24, Y25], TODAY)).toBeNull();
    expect(findPreviousIncomplete([], [Y24, Y25], TODAY)).toBeNull();
  });

  it("the latest earlier year wins", () => {
    const Y23 = { id: "y23", startDate: "2024-01-01", endDate: "2024-12-31" };
    const rows = [{ importId: "old", fiscalYearId: "y23", batchCount: 4 }, { importId: "newer", fiscalYearId: "y24", batchCount: 3 }];
    expect(findPreviousIncomplete(rows, [Y23, Y24, Y25], TODAY)?.fiscalYear).toBe("2025-01-01");
  });

  it("tells which year an undo reversed", () => {
    expect(undoNotice({ reversed: 2, entry_ids: [], fiscal_year: "2025-01-01" }, TODAY)).toEqual({ kind: "previous", year: "2025", count: 2 });
    expect(undoNotice({ reversed: 1, entry_ids: [], fiscal_year: "2026-01-01" }, TODAY)).toEqual({ kind: "current", year: "2026", count: 1 });
    // an older server answer without fiscal_year: the current year, as before
    expect(undoNotice({ reversed: 3 }, TODAY)).toEqual({ kind: "current", year: "", count: 3 });
  });
});

describe("the check path keeps the details of incomplete_previous_year (T002C fix I1)", () => {
  const ERR = { field: "opening", code: "incomplete_previous_year", fiscal_year: "2025-01-01", applied: 2, batch_count: 5 };

  it("mapBatchErrors keeps every key of an error without a row", () => {
    expect(mapBatchErrors(0, { errors: [ERR] }).other).toEqual([ERR]);
  });

  it("validateOpeningPlan: a validate answer with the code gives a failure the screen recognises", async () => {
    const plan = planOpeningImport(rows(3), { batchSize: 2 });
    const out = await validateOpeningPlan(plan, async () => okRes({ valid: false, errors: [ERR] }));
    expect(out.ok).toBe(false);
    expect(incompletePreviousOf((out as { failure?: BatchResult }).failure)).toEqual({ fiscalYear: "2025-01-01", applied: 2, batchCount: 5 });
  });

  it("checkOpeningImport on a fresh check: the same", async () => {
    const out = await checkOpeningImport("11111111-1111-4111-8111-111111111111", rows(2), 900, async () => okRes({ valid: false, errors: [ERR] }));
    expect(out.blocked).toBe(false);
    expect(incompletePreviousOf((out.outcome as { failure?: BatchResult }).failure)?.fiscalYear).toBe("2025-01-01");
  });
});

describe("undoRefusal (T002C fix I2)", () => {
  it("a closed opening month of that year: reopen it, then undo", () => {
    expect(undoRefusal({ ok: false, code: "PERIOD_CLOSED", detail: { date: "2025-01-01" } })).toEqual({ kind: "periodClosed", year: "2025" });
  });
  it("a closed year: final", () => {
    expect(undoRefusal({ ok: false, code: "PERIOD_CLOSED", detail: { date: "2025-01-01", reason: "year_closed" } }))
      .toEqual({ kind: "yearClosed", year: "2025" });
  });
  it("anything else is not an undo refusal of this kind", () => {
    expect(undoRefusal({ ok: false, code: "VALIDATION_FAILED" })).toBeNull();
    expect(undoRefusal({ ok: true })).toBeNull();
    expect(undoRefusal(undefined)).toBeNull();
  });
});

describe("the year the owner's undo reverses (T002D)", () => {
  const TODAY = "2026-01-03";
  const prev25 = { fiscalYear: "2025-01-01", applied: 1, batchCount: 2 };
  const prev24 = { fiscalYear: "2024-01-01", applied: 1, batchCount: 3 };

  it("announces the earlier year when an incomplete import exists, else this year", () => {
    expect(undoAnnouncement(prev25, TODAY)).toEqual({ kind: "previous", year: "2025" });
    expect(undoAnnouncement(null, TODAY)).toEqual({ kind: "current", year: "2026" });
  });

  it("the server reversed what was announced: no difference, nothing remains", () => {
    expect(undoOutcome({ kind: "previous", year: "2025" }, { reversed: 2, fiscal_year: "2025-01-01" }, null, TODAY))
      .toEqual({ kind: "previous", year: "2025", count: 2, differs: false, remainingYear: null });
  });

  it("a stale announcement (this year) while the server undid an earlier year: said explicitly", () => {
    expect(undoOutcome({ kind: "current", year: "2026" }, { reversed: 1, fiscal_year: "2025-01-01" }, null, TODAY).differs).toBe(true);
    expect(undoOutcome({ kind: "previous", year: "2024" }, { reversed: 1, fiscal_year: "2025-01-01" }, null, TODAY).differs).toBe(true);
  });

  it("another incomplete earlier import remains after the undo (M9)", () => {
    expect(undoOutcome({ kind: "previous", year: "2025" }, { reversed: 1, fiscal_year: "2025-01-01" }, prev24, TODAY))
      .toMatchObject({ kind: "previous", year: "2025", remainingYear: "2024", differs: false });
  });

  it("an answer without fiscal_year counts as this year", () => {
    expect(undoOutcome({ kind: "current", year: "2026" }, { reversed: 3 }, null, TODAY))
      .toEqual({ kind: "current", year: "2026", count: 3, differs: false, remainingYear: null });
  });
});
