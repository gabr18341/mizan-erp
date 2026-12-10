import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const session = vi.hoisted(() => ({ rpc: vi.fn(), getClaims: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createServerClient: async () => ({ rpc: session.rpc, auth: { getClaims: session.getClaims } }),
}));

import { posRepo } from "../repository";
import { setPosPinAction, syncPosBatchAction } from "../actions";

const C = "00000000-0000-4000-8000-000000000001";
const T = "00000000-0000-4000-8000-000000000002";

beforeEach(() => {
  vi.resetAllMocks();
  session.getClaims.mockResolvedValue({ data: { claims: { sub: "u1" } }, error: null });
});
afterEach(() => vi.restoreAllMocks());

describe("posRepo", () => {
  it("calls the POS RPCs with their parameters", async () => {
    session.rpc.mockResolvedValue({ data: { ok: 1 }, error: null, status: 200 });
    await posRepo.bootstrap(C, T);
    await posRepo.delta(C, T, "2026-12-06T08:00:00Z");
    await posRepo.sync(C, T, { docs: [] });
    await posRepo.posPinSet(C, "2468", null);
    expect(session.rpc.mock.calls).toEqual([
      ["pos_bootstrap", { p_company_id: C, p_terminal_id: T }],
      ["pos_delta", { p_company_id: C, p_terminal_id: T, p_since: "2026-12-06T08:00:00Z" }],
      ["pos_sync", { p_company_id: C, p_terminal_id: T, p_batch: { docs: [] } }],
      ["pos_pin_set", { p_company_id: C, p_pin: "2468" }],
    ]);
  });

  it("maps TERMINAL_NOT_ACTIVE and RATE_LIMITED (with retry_after)", async () => {
    session.rpc.mockResolvedValueOnce({ data: null, error: { code: "P0001", message: "TERMINAL_NOT_ACTIVE" }, status: 400 });
    expect(await posRepo.sync(C, T, {})).toMatchObject({ ok: false, code: "TERMINAL_NOT_ACTIVE" });
    session.rpc.mockResolvedValueOnce({ data: null, error: { code: "PT429", message: "RATE_LIMITED", details: '{"retry_after":12}' }, status: 429 });
    expect(await posRepo.sync(C, T, {})).toMatchObject({ ok: false, code: "RATE_LIMITED", detail: { retry_after: 12 } });
  });

  it("E3-I2: a statement timeout (57014) is told apart, so the device makes the request smaller", async () => {
    session.rpc.mockResolvedValueOnce({ data: null, error: { code: "57014", message: "canceling statement due to statement timeout" }, status: 500 });
    expect(await posRepo.sync(C, T, { docs: [] })).toEqual({ ok: false, code: "UNKNOWN", detail: { reason: "statement_timeout" } });
  });
});

describe("syncPosBatchAction: the ordered docs envelope (E3-C1)", () => {
  const doc = (seq: number, kind = "invoice") => ({ kind, seq, payload: { client_uuid: "x" } }) as never;
  it("validates the input before the session and the RPC", async () => {
    expect(await syncPosBatchAction({ companyId: "x", terminalId: T, batch: { docs: [] } })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    const many = { docs: Array.from({ length: 51 }, (_, i) => doc(i)) };
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: many })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    // the old keyed lists are gone
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: { invoices: [] } as never })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    // seq must strictly increase; the kind is one of four
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: { docs: [doc(2), doc(2)] } })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: { docs: [doc(1, "refund")] } })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(session.rpc).not.toHaveBeenCalled();
  });

  it("refuses without a session and otherwise returns the sync answer", async () => {
    session.getClaims.mockResolvedValueOnce({ data: null, error: null });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: { docs: [] } })).toMatchObject({ ok: false, code: "NOT_AUTHENTICATED" });
    session.rpc.mockResolvedValue({ data: { results: [], server_time: "t" }, error: null, status: 200 });
    const batch = { docs: [doc(1, "shift"), doc(2), doc(5, "shift_close")] };
    // N4b round 1 (C1): documents travel only with the user they are meant for, the session's
    const U = "00000000-0000-4000-8000-0000000000e9";
    session.getClaims.mockResolvedValue({ data: { claims: { sub: U } }, error: null });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch, uploaderUserId: U })).toEqual({ ok: true, data: { results: [], server_time: "t" }, warnings: [] });
    expect(session.rpc).toHaveBeenCalledWith("pos_sync", { p_company_id: C, p_terminal_id: T, p_batch: batch });
  });
});

describe("syncPosBatchAction: the uploader named by the device (O41, nav N4b)", () => {
  const U1 = "00000000-0000-4000-8000-0000000000e1";
  const U2 = "00000000-0000-4000-8000-0000000000e2";
  it("another account's session uploads nothing meant for the device's account; the same account's does", async () => {
    session.getClaims.mockResolvedValue({ data: { claims: { sub: U2 } }, error: null });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: { docs: [] }, uploaderUserId: U1 }))
      .toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { field: "uploaderUserId", code: "changed" } });
    expect(session.rpc).not.toHaveBeenCalled();
    session.rpc.mockResolvedValue({ data: { results: [], server_time: "t" }, error: null, status: 200 });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: { docs: [] }, uploaderUserId: U2 })).toMatchObject({ ok: true });
  });
});

describe("syncPosBatchAction: a batch with documents names its uploader (N4b round 1, C1)", () => {
  it("refuses documents without uploaderUserId before the session and the RPC; the empty probe may omit it", async () => {
    session.getClaims.mockResolvedValue({ data: { claims: { sub: "00000000-0000-4000-8000-0000000000e1" } }, error: null });
    const r = await syncPosBatchAction({ companyId: C, terminalId: T, batch: { docs: [{ kind: "invoice", seq: 1, payload: { client_uuid: "x" } }] } as never });
    expect(r).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(JSON.stringify(r)).toContain("uploaderUserId");
    expect(session.rpc).not.toHaveBeenCalled();
    session.rpc.mockResolvedValue({ data: { results: [], server_time: "t" }, error: null, status: 200 });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: { docs: [] } })).toMatchObject({ ok: true });
  });
});

describe("the envelope's cap is the protocol's", () => {
  it("POS_BATCH_MAX = SYNC_MAX_DOCS", async () => {
    const { POS_BATCH_MAX } = await import("../schemas");
    const { SYNC_MAX_DOCS } = await import("@/pos/protocol");
    expect(POS_BATCH_MAX).toBe(SYNC_MAX_DOCS);
  });

  // review M1: the server-action body limit is ~4 MB (the receipt image), so the action itself holds a batch to the device's byte cap
  it("the action refuses a batch above SYNC_MAX_BYTES and takes one at exactly the cap, before the session and the RPC", async () => {
    const { SYNC_MAX_BYTES, syncBatchBytes } = await import("@/pos/protocol");
    const sized = (bytes: number) => {
      const d = (note: string) => ({ kind: "invoice", seq: 1, payload: { client_uuid: "x", note } });
      const pad = bytes - syncBatchBytes([d("")]);
      const batch = { docs: [d("a".repeat(pad))] };
      expect(syncBatchBytes(batch.docs)).toBe(bytes);
      return batch as never;
    };
    session.getClaims.mockResolvedValue({ data: null, error: null }); // a batch that passes the schema stops at the session
    // a batch with documents names its uploader (N4b round 1, C1)
    const U = "00000000-0000-4000-8000-0000000000e9";
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: sized(SYNC_MAX_BYTES + 1), uploaderUserId: U })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: sized(SYNC_MAX_BYTES), uploaderUserId: U })).toMatchObject({ ok: false, code: "NOT_AUTHENTICATED" });
    // two documents: the comma between them counts, as on the device
    const two = { docs: [{ kind: "shift", seq: 1, payload: { a: "b".repeat(1000) } }, { kind: "invoice", seq: 2, payload: { a: "c".repeat(1000) } }] };
    expect(syncBatchBytes(two.docs)).toBe(JSON.stringify(two.docs).length - 2);
    expect(session.rpc).not.toHaveBeenCalled();
  });

  it("whatever the device cuts with takeBatch passes the action's cap (Arabic text counts its UTF-8 bytes)", async () => {
    const { SYNC_MAX_BYTES, SYNC_MAX_DOCS, buildSyncBatch, syncBatchBytes, takeBatch } = await import("@/pos/protocol");
    session.getClaims.mockResolvedValue({ data: null, error: null }); // past the schema = stopped at the session
    const send = async (batch: unknown) => (await syncPosBatchAction({ companyId: C, terminalId: T, batch: batch as never, uploaderUserId: "00000000-0000-4000-8000-0000000000e9" })) as { code?: string };
    const rows = Array.from({ length: SYNC_MAX_DOCS }, (_, i) => ({
      key: `k${i}`, kind: "invoice" as const, seq: i + 1, doc: { client_uuid: `u${i}`, note: "أرز النيل ".repeat(1500 + 97 * i) } as never,
    }));
    const batch = buildSyncBatch(takeBatch(rows));
    expect(batch.docs.length).toBeGreaterThan(1);
    expect(batch.docs.length).toBeLessThan(rows.length); // the cap, not the count, cut it
    expect(syncBatchBytes(batch.docs)).toBeLessThanOrEqual(SYNC_MAX_BYTES);
    expect(await send(batch)).toMatchObject({ code: "NOT_AUTHENTICATED" });
    // one more document than takeBatch chose is over the cap and refused
    const over = buildSyncBatch(rows.slice(0, batch.docs.length + 1));
    expect(syncBatchBytes(over.docs)).toBeGreaterThan(SYNC_MAX_BYTES);
    expect(await send(over)).toMatchObject({ code: "VALIDATION_FAILED" });
    // the transport would carry it (the body limit is ~4 MB): only the action's cap refuses it
    const { ATTACHMENT_BODY_LIMIT_BYTES } = await import("@/features/sales/attachment");
    expect(new TextEncoder().encode(JSON.stringify({ companyId: C, terminalId: T, batch: over })).length).toBeLessThan(ATTACHMENT_BODY_LIMIT_BYTES);
    expect(session.rpc).not.toHaveBeenCalled();
  });
});

describe("setPosPinAction: a change or a clear needs the current PIN (round 1, I-3)", () => {
  it("sends p_current_pin only when given; INVALID_PIN is an answer, not an error", async () => {
    session.rpc.mockResolvedValueOnce({ data: { ok: false, code: "INVALID_PIN", locked_until: "2026-12-06T09:05:00Z" }, error: null, status: 200 });
    expect(await setPosPinAction({ companyId: C, pin: "8642", currentPin: "1111" })).toEqual({
      ok: true, data: { ok: false, code: "INVALID_PIN", locked_until: "2026-12-06T09:05:00Z" }, warnings: [],
    });
    expect(session.rpc).toHaveBeenLastCalledWith("pos_pin_set", { p_company_id: C, p_pin: "8642", p_current_pin: "1111" });
    session.rpc.mockResolvedValueOnce({ data: { ok: true, has_pos_pin: false }, error: null, status: 200 });
    await setPosPinAction({ companyId: C, pin: null, currentPin: "8642" });
    expect(session.rpc).toHaveBeenLastCalledWith("pos_pin_set", { p_company_id: C, p_pin: null, p_current_pin: "8642" });
    expect(await setPosPinAction({ companyId: C, pin: "8642", currentPin: "12" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
  });

  it("the form's messages: the wait time when locked, never which part was wrong, never a raw code", async () => {
    const { posPinMessage } = await import("../components/PosPinSettings");
    const now = Date.parse("2026-12-06T09:00:00Z");
    expect(posPinMessage({ ok: true, warnings: [], data: { ok: true, has_pos_pin: true } }, now)).toEqual({ key: "saved", ok: true });
    expect(posPinMessage({ ok: true, warnings: [], data: { ok: true, has_pos_pin: false } }, now)).toEqual({ key: "cleared", ok: true });
    expect(posPinMessage({ ok: true, warnings: [], data: { ok: false, code: "INVALID_PIN" } }, now)).toEqual({ key: "errors.notAccepted", ok: false });
    expect(posPinMessage({ ok: true, warnings: [], data: { ok: false, code: "INVALID_PIN", locked_until: "2026-12-06T09:04:10Z" } }, now))
      .toEqual({ key: "errors.locked", values: { minutes: 5 }, ok: false });
    expect(posPinMessage({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "pin", code: "same_as_approval_pin" }] } }, now).key).toBe("errors.same_as_approval_pin");
    expect(posPinMessage({ ok: false, code: "RATE_LIMITED" }, now).key).toBe("errors.RATE_LIMITED");
    expect(posPinMessage({ ok: false, code: "NOT_A_MEMBER" }, now).key).toBe("errors.NOT_A_MEMBER");
    expect(posPinMessage({ ok: false, code: "UNKNOWN" }, now).key).toBe("errors.other");
  });
});

describe("setPosPinAction (fix wave 3 item 3)", () => {
  it("4-6 digits or null, the member's own (no member id is sent), never logged", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    expect(await setPosPinAction({ companyId: C, pin: "12" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(await setPosPinAction({ companyId: C, pin: "1234567" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(session.rpc).not.toHaveBeenCalled();
    session.rpc.mockResolvedValueOnce({ data: { ok: true, has_pos_pin: true }, error: null, status: 200 });
    expect(await setPosPinAction({ companyId: C, pin: "8642" })).toEqual({ ok: true, data: { ok: true, has_pos_pin: true }, warnings: [] });
    expect(session.rpc).toHaveBeenLastCalledWith("pos_pin_set", { p_company_id: C, p_pin: "8642" });
    session.rpc.mockResolvedValueOnce({ data: null, error: { code: "P0001", message: "VALIDATION_FAILED", details: '{"errors":[{"field":"pin","code":"same_as_approval_pin"}]}' }, status: 400 });
    expect(await setPosPinAction({ companyId: C, pin: "1111" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ code: "same_as_approval_pin" }] } });
    session.rpc.mockResolvedValueOnce({ data: null, error: { code: "XX000", message: "boom" }, status: 500 });
    await setPosPinAction({ companyId: C, pin: "1357" });
    expect(JSON.stringify(log.mock.calls)).not.toContain("1357");
    session.rpc.mockResolvedValueOnce({ data: { ok: true, has_pos_pin: false }, error: null, status: 200 });
    expect(await setPosPinAction({ companyId: C, pin: null })).toMatchObject({ ok: true });
  });
});

describe("the receipt width (E4-I5: the bootstrap delivers `receipt`, not `receipt_width`)", () => {
  it("prints 58 mm when the company's receipt setting, the branch, or the old key says so; else 80", async () => {
    const { receiptWidth } = await import("../components/receipt-width");
    expect(receiptWidth({ receipt: { width: 58 } })).toBe(58);
    expect(receiptWidth({ receipt: "58" })).toBe(58);
    expect(receiptWidth({ receipt: { width: 80 }, branch: { receipt_width: 58 } })).toBe(58);
    expect(receiptWidth({ receipt: { width: 58 }, branch: { receipt: { width: 80 } } })).toBe(80);
    expect(receiptWidth({ receipt_width: 58 })).toBe(58);
    expect(receiptWidth({ receipt: { header: "x" } })).toBe(80);
    expect(receiptWidth({})).toBe(80);
  });
});
