import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const session = vi.hoisted(() => ({ rpc: vi.fn(), getClaims: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createServerClient: async () => ({ rpc: session.rpc, auth: { getClaims: session.getClaims } }),
}));

import { posRepo } from "../repository";
import { syncPosBatchAction } from "../actions";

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
    await posRepo.sync(C, T, { invoices: [] });
    expect(session.rpc.mock.calls).toEqual([
      ["pos_bootstrap", { p_company_id: C, p_terminal_id: T }],
      ["pos_delta", { p_company_id: C, p_terminal_id: T, p_since: "2026-12-06T08:00:00Z" }],
      ["pos_sync", { p_company_id: C, p_terminal_id: T, p_batch: { invoices: [] } }],
    ]);
  });

  it("maps TERMINAL_NOT_ACTIVE and RATE_LIMITED (with retry_after)", async () => {
    session.rpc.mockResolvedValueOnce({ data: null, error: { code: "P0001", message: "TERMINAL_NOT_ACTIVE" }, status: 400 });
    expect(await posRepo.sync(C, T, {})).toMatchObject({ ok: false, code: "TERMINAL_NOT_ACTIVE" });
    session.rpc.mockResolvedValueOnce({ data: null, error: { code: "PT429", message: "RATE_LIMITED", details: '{"retry_after":12}' }, status: 429 });
    expect(await posRepo.sync(C, T, {})).toMatchObject({ ok: false, code: "RATE_LIMITED", detail: { retry_after: 12 } });
  });
});

describe("syncPosBatchAction", () => {
  it("validates the input before the session and the RPC", async () => {
    expect(await syncPosBatchAction({ companyId: "x", terminalId: T, batch: {} })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    const many = { invoices: Array.from({ length: 51 }, () => ({})) };
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: many })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: { other: [] } as never })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(session.rpc).not.toHaveBeenCalled();
  });

  it("refuses without a session and otherwise returns the sync answer", async () => {
    session.getClaims.mockResolvedValueOnce({ data: null, error: null });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: {} })).toMatchObject({ ok: false, code: "NOT_AUTHENTICATED" });
    session.rpc.mockResolvedValue({ data: { results: [], server_time: "t" }, error: null, status: 200 });
    expect(await syncPosBatchAction({ companyId: C, terminalId: T, batch: { invoices: [] } })).toEqual({
      ok: true, data: { results: [], server_time: "t" }, warnings: [],
    });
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
