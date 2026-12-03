import { beforeEach, describe, expect, it, vi } from "vitest";

const svc = vi.hoisted(() => ({ currentUserId: vi.fn<() => Promise<string | null>>() }));
const stock = vi.hoisted(() => ({
  saveTransfer: vi.fn(), receiveTransfer: vi.fn(), requestApproval: vi.fn(), postAdjustment: vi.fn(), recordCount: vi.fn(), validateOpening: vi.fn(),
  reverseAdjustment: vi.fn(), undoOpening: vi.fn(),
}));
vi.mock("../service", () => ({ inventoryService: svc, stockService: stock }));

import {
  postAdjustmentAction, receiveTransferAction, recordCountAction, requestApprovalAction, reverseAdjustmentAction, saveTransferAction, undoOpeningAction, validateOpeningAction,
} from "../actions";

const C = "11111111-1111-4111-8111-111111111111";
const W = "22222222-2222-4222-8222-222222222222";
const I = "33333333-3333-4333-8333-333333333333";
const R = "44444444-4444-4444-8444-444444444444";
beforeEach(() => { vi.resetAllMocks(); svc.currentUserId.mockResolvedValue("u"); for (const f of Object.values(stock)) f.mockResolvedValue({ ok: true, data: {}, warnings: [] }); });

describe("stock document actions: zod first, then the session, then one service call", () => {
  it("a quantity with a comma or a sign never reaches the service (R41a: the screen already refused it)", async () => {
    for (const qty of ["1,500", "-2", "1e3", "", "0"]) {
      const res = await saveTransferAction({ companyId: C, requestId: R, sourceWarehouseId: W, destWarehouseId: W, lines: [{ itemId: I, unitId: I, qty }] });
      expect(res).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    }
    expect(stock.saveTransfer).not.toHaveBeenCalled();
    expect(svc.currentUserId).not.toHaveBeenCalled();
  });
  it("received and counted quantities may be zero (counted to zero is a count)", async () => {
    await receiveTransferAction({ companyId: C, transferId: W, requestId: R, lines: [{ lineId: I, qtyReceived: "0", note: "تالف" }] });
    expect(stock.receiveTransfer).toHaveBeenCalled();
    await recordCountAction({ companyId: C, countId: W, requestId: R, lines: [{ itemId: I, countedQty: "0" }] });
    expect(stock.recordCount).toHaveBeenCalled();
  });
  it("a count record call holds at most 500 lines (the RPC's limit); the screen sends in chunks", async () => {
    const lines = Array.from({ length: 501 }, () => ({ itemId: I, countedQty: "1" }));
    expect(await recordCountAction({ companyId: C, countId: W, requestId: R, lines })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
  });
  it("approval context: only the RPCs' own reasons; no permission chosen by the browser", async () => {
    const base = { companyId: C, approverMemberId: W, pin: "1234" };
    expect(await requestApprovalAction({ ...base, context: { type: "stock_write_off", id: I, reason: "post-v3" } })).toMatchObject({ ok: true });
    for (const reason of ["post", "post-v0", "post-v2x", "anything"]) {
      expect(await requestApprovalAction({ ...base, context: { type: "stock_write_off", id: I, reason } as never })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    }
    expect(await requestApprovalAction({ ...base, context: { type: "stock_transfer", id: I, reason: "post-v1" } as never })).toMatchObject({ ok: false });
    expect(await requestApprovalAction({ ...base, permission: "settings.manage", context: { type: "stock_transfer", id: I, reason: "transfer_shortage" } } as never)).toMatchObject({ ok: true });
    expect(stock.requestApproval.mock.calls.at(-1)?.[0]).not.toHaveProperty("permission");
  });
  it("post needs the version shown and a request id", async () => {
    expect(await postAdjustmentAction({ companyId: C, adjustmentId: I, requestId: R } as never)).toMatchObject({ ok: false });
    expect(await postAdjustmentAction({ companyId: C, adjustmentId: I, requestId: R, version: 2 })).toMatchObject({ ok: true });
  });
  it("reversal and undo need a reason; opening takes at most 1000 rows", async () => {
    expect(await reverseAdjustmentAction({ companyId: C, adjustmentId: I, requestId: R, reason: "  " })).toMatchObject({ ok: false });
    expect(await undoOpeningAction({ companyId: C, openingId: I, reason: "" })).toMatchObject({ ok: false });
    const row = { warehouse_code: "MAIN", item_code: "A", unit: "حبة", qty: "1", unit_cost: "0" };
    expect(await validateOpeningAction({ companyId: C, rows: Array.from({ length: 1001 }, () => row) })).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(await validateOpeningAction({ companyId: C, rows: [row] })).toMatchObject({ ok: true });
  });
});

describe("opening stock row cap", () => {
  it("the browser's copy of the cap equals the action schema's (zod stays out of the browser)", async () => {
    const { OPENING_MAX_ROWS } = await import("../schemas");
    const { OPENING_ROWS_CAP } = await import("../components/stock/stock-model");
    expect(OPENING_ROWS_CAP).toBe(OPENING_MAX_ROWS);
  });
});
