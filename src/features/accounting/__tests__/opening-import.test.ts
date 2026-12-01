import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  OPENING_BATCH_SIZE,
  applyOpeningBalances,
  fingerprintRows,
  loadSavedImport,
  mapBatchErrors,
  planFor,
  planOpeningImport,
  saveImport,
  validateOpeningPlan,
} from "../components/opening-import";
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

  it("sums the difference over the batches, keeps the last batch's warnings and the resume point", async () => {
    const plan = planOpeningImport(rows(4), { batchSize: 2 });
    const out = await validateOpeningPlan(plan, async (p) => okRes({
      valid: true, errors: [], difference: p.batchNo === 1 ? "100.10" : -0.1,
      warnings: p.batchNo === 2 ? [{ code: "OPENING_NOT_ZERO" }] : [], import: { applied: 1 } }));
    expect(out).toEqual({ ok: true, difference: "100.00", alreadyApplied: false, warnings: [{ code: "OPENING_NOT_ZERO" }], resumeFrom: 2 });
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
