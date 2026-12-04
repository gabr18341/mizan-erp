import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ rpc: vi.fn(), from: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc: db.rpc, from: db.from, auth: { getClaims: async () => ({ data: { claims: { sub: "u1" } }, error: null }) } }) }));

import { stockRepo } from "../repository";
import { makeStockService } from "../service";
import type { InventoryRepo, StockRepo } from "../repository";

const C = "11111111-1111-4111-8111-111111111111";
const T = "22222222-2222-4222-8222-222222222222";
const ok = <T,>(data: T) => ({ ok: true as const, data, warnings: [] });
beforeEach(() => vi.resetAllMocks());

describe("stockRepo RPCs: exact argument names (signatures never change)", () => {
  it("calls every document RPC with its catalog arguments", async () => {
    db.rpc.mockResolvedValue({ data: { id: "x" }, error: null });
    await stockRepo.openingStockValidate(C, [{ a: 1 }]);
    expect(db.rpc).toHaveBeenLastCalledWith("opening_stock_validate", { p_company_id: C, p_rows: [{ a: 1 }] });
    await stockRepo.openingStockApply(C, { request_id: "r", rows: [] });
    expect(db.rpc).toHaveBeenLastCalledWith("opening_stock_apply", { p_company_id: C, p_rows: { request_id: "r", rows: [] } });
    await stockRepo.openingStockUndo(C, T, "خطأ");
    expect(db.rpc).toHaveBeenLastCalledWith("opening_stock_undo", { p_company_id: C, p_opening_id: T, p_reason: "خطأ" });
    await stockRepo.transferSaveDraft(C, { lines: [] });
    expect(db.rpc).toHaveBeenLastCalledWith("stock_transfer_save_draft", { p_company_id: C, p_transfer: { lines: [] } });
    await stockRepo.transferSend(C, T);
    expect(db.rpc).toHaveBeenLastCalledWith("stock_transfer_send", { p_company_id: C, p_transfer_id: T });
    await stockRepo.transferReceive(C, T, { lines: [] }, null);
    expect(db.rpc).toHaveBeenLastCalledWith("stock_transfer_receive", { p_company_id: C, p_transfer_id: T, p_lines: { lines: [] } });
    await stockRepo.transferReceive(C, T, { lines: [] }, { token: "tok" });
    expect(db.rpc).toHaveBeenLastCalledWith("stock_transfer_receive", { p_company_id: C, p_transfer_id: T, p_lines: { lines: [] }, p_approval: { token: "tok" } });
    await stockRepo.transferCancel(C, T, null);
    expect(db.rpc).toHaveBeenLastCalledWith("stock_transfer_cancel", { p_company_id: C, p_transfer_id: T });
    await stockRepo.countStart(C, T, { request_id: "r" });
    expect(db.rpc).toHaveBeenLastCalledWith("stock_count_start", { p_company_id: C, p_warehouse_id: T, p_scope: { request_id: "r" } });
    await stockRepo.countRecord(C, T, { lines: [] });
    expect(db.rpc).toHaveBeenLastCalledWith("stock_count_record", { p_company_id: C, p_count_id: T, p_lines: { lines: [] } });
    await stockRepo.countSubmit(C, T);
    expect(db.rpc).toHaveBeenLastCalledWith("stock_count_submit", { p_company_id: C, p_count_id: T });
    await stockRepo.countPost(C, T);
    expect(db.rpc).toHaveBeenLastCalledWith("stock_count_post", { p_company_id: C, p_count_id: T });
    await stockRepo.countCancel(C, T, "لا داعي");
    expect(db.rpc).toHaveBeenLastCalledWith("stock_count_cancel", { p_company_id: C, p_count_id: T, p_reason: "لا داعي" });
    await stockRepo.adjustmentSaveDraft(C, { reason: "damaged" });
    expect(db.rpc).toHaveBeenLastCalledWith("stock_adjustment_save_draft", { p_company_id: C, p_adjustment: { reason: "damaged" } });
    await stockRepo.adjustmentCancel(C, T, null);
    expect(db.rpc).toHaveBeenLastCalledWith("stock_adjustment_cancel", { p_company_id: C, p_adjustment_id: T });
    await stockRepo.adjustmentPost(C, T, { version: 2 }, "r");
    expect(db.rpc).toHaveBeenLastCalledWith("stock_adjustment_post", { p_company_id: C, p_adjustment_id: T, p_approval: { version: 2 }, p_request_id: "r" });
    await stockRepo.adjustmentReverse(C, T, "خطأ", null, "r");
    expect(db.rpc).toHaveBeenLastCalledWith("stock_adjustment_reverse", { p_company_id: C, p_adjustment_id: T, p_reason: "خطأ", p_request_id: "r" });
    await stockRepo.approvalRequestV2(C, T, "1234", "inventory.adjust", { type: "stock_write_off", id: T, reason: "post-v2" });
    expect(db.rpc).toHaveBeenLastCalledWith("approval_request_v2", {
      p_company_id: C, p_approver_member_id: T, p_pin: "1234", p_permission: "inventory.adjust", p_context: { type: "stock_write_off", id: T, reason: "post-v2" },
    });
  });
});

describe("cost confidentiality: the document layer never reads a cost table", () => {
  it("repository.ts names no cost table or column in the stock section", () => {
    const src = readFileSync("src/features/inventory/repository.ts", "utf8");
    const stock = src.slice(src.indexOf("stock documents (T003 Task 9b)"));
    const code = stock.split("\n").filter((l) => !/^\s*(\/\/|\*|\/\*\*)/.test(l)).join("\n");
    expect(code).not.toMatch(/line_costs|stock_move_costs|item_costs|cost_amount|avg_cost|last_cost|stock_value/);
  });
  it("document reads name their columns (no select(\"*\")): a future column cannot reach a page unchecked (minor 4)", () => {
    const src = readFileSync("src/features/inventory/repository.ts", "utf8");
    expect(src.slice(src.indexOf("stock documents (T003 Task 9b)"))).not.toMatch(/select\("\*"\)/);
  });
  it("the view models have no cost field", () => {
    const types = readFileSync("src/types/stock.ts", "utf8").split("\n").filter((l) => !/^\s*\/\//.test(l)).join("\n");
    expect(types).not.toMatch(/\bcost\w*\s*[?]?:/i);
  });
});

function repoWith(over: Partial<Record<keyof StockRepo, unknown>> = {}) {
  const r = {
    transferSend: vi.fn(async () => ok({ status: "sent" })), transferCancel: vi.fn(async () => ok({ status: "cancelled" })),
    transferSaveDraft: vi.fn(async () => ok({ id: "t" })), transferReceive: vi.fn(async () => ok({ status: "received" })),
    adjustmentPost: vi.fn(async () => ok({ status: "posted" })), adjustmentVersion: vi.fn(async () => 3),
    adjustmentSaveDraft: vi.fn(async () => ok({ id: "a" })), adjustmentReverse: vi.fn(async () => ok({ id: "r" })),
    approvalRequestV2: vi.fn(async () => ok({ ok: true, approval_token: "tok-123456789", expires_at: "2026-12-03T10:02:00Z" })),
    approvers: vi.fn(async () => [{ memberId: "m1", email: "me@x", role: "branch_manager" }, { memberId: "m2", email: "boss@x", role: "owner" }]),
    people: vi.fn(async () => [{ userId: "u1", memberId: "m1", email: "me@x", role: "branch_manager" }]),
    countStart: vi.fn(async () => ok({ id: "k" })), countRecord: vi.fn(async () => ok({ recorded: 1 })),
    openingStockValidate: vi.fn(async () => ok({ valid: true })), openingStockApply: vi.fn(async () => ok({ id: "o" })),
    ...over,
  };
  return r as unknown as StockRepo & typeof r;
}
const svc = (r: StockRepo) => makeStockService(r, {} as InventoryRepo);

describe("stockService payloads", () => {
  it("a new transfer carries its request id; an edit does not (the RPC takes it for creation only); empty optional keys are left out", async () => {
    const r = repoWith();
    await svc(r).saveTransfer({ companyId: C, requestId: T, sourceWarehouseId: "s", destWarehouseId: "d", lines: [{ itemId: "i", unitId: "u", qty: "24" }] } as never);
    expect(r.transferSaveDraft).toHaveBeenLastCalledWith(C, { request_id: T, source_warehouse_id: "s", dest_warehouse_id: "d", lines: [{ item_id: "i", unit_id: "u", qty: "24" }] });
    await svc(r).saveTransfer({ companyId: C, id: "t", requestId: T, sourceWarehouseId: "s", destWarehouseId: "d", staged: true, lines: [{ itemId: "i", unitId: "u", qty: "1", batchId: "b", note: "ن" }] } as never);
    expect(r.transferSaveDraft).toHaveBeenLastCalledWith(C, { id: "t", source_warehouse_id: "s", dest_warehouse_id: "d", note: null, staged: true, lines: [{ item_id: "i", unit_id: "u", qty: "1", batch_id: "b", note: "ن" }] });
  });
  it("receive sends EVERY line in the object form with the request id, and the token only when given", async () => {
    const r = repoWith();
    await svc(r).receiveTransfer({ companyId: C, transferId: T, requestId: "rq", lines: [{ lineId: "l1", qtyReceived: "10" }, { lineId: "l2", qtyReceived: "0", note: "تالف" }] } as never);
    expect(r.transferReceive).toHaveBeenLastCalledWith(C, T, { request_id: "rq", lines: [{ line_id: "l1", qty_received: "10" }, { line_id: "l2", qty_received: "0", note: "تالف" }] }, null);
    await svc(r).receiveTransfer({ companyId: C, transferId: T, requestId: "rq", lines: [{ lineId: "l1", qtyReceived: "9", note: "ن" }], approvalToken: "tok-123456789" } as never);
    expect((r.transferReceive as unknown as { mock: { calls: unknown[][] } }).mock.calls[1][3]).toEqual({ token: "tok-123456789" });
  });
  it("send retried after a lost answer: DOCUMENT_NOT_DRAFT {sent|received} means the first went through (TRD 03 §5.4 m-6)", async () => {
    const r = repoWith({ transferSend: vi.fn(async () => ({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "received" } })) });
    expect(await svc(r).sendTransfer({ companyId: C, transferId: T })).toMatchObject({ ok: true, data: { status: "received", alreadyDone: true } });
    const r2 = repoWith({ transferSend: vi.fn(async () => ({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "cancelled" } })) });
    expect(await svc(r2).sendTransfer({ companyId: C, transferId: T })).toMatchObject({ ok: false, code: "DOCUMENT_NOT_DRAFT" });
    const r3 = repoWith({ transferCancel: vi.fn(async () => ({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "cancelled" } })) });
    expect(await svc(r3).cancelTransfer({ companyId: C, transferId: T, reason: undefined })).toMatchObject({ ok: true, data: { status: "cancelled" } });
  });
  it("write-off post from the own session sends {version}; with a token sends {token} only", async () => {
    const r = repoWith();
    await svc(r).postAdjustment({ companyId: C, adjustmentId: T, version: 2, requestId: "rq" });
    expect(r.adjustmentPost).toHaveBeenLastCalledWith(C, T, { version: 2 }, "rq");
    await svc(r).postAdjustment({ companyId: C, adjustmentId: T, version: 2, requestId: "rq", approvalToken: "tok-123456789" });
    expect(r.adjustmentPost).toHaveBeenLastCalledWith(C, T, { token: "tok-123456789" }, "rq");
  });
  it("a token refused because the draft changed meanwhile is reported as version/stale (reload and ask again), never retried", async () => {
    const r = repoWith({ adjustmentPost: vi.fn(async () => ({ ok: false, code: "INVALID_APPROVER" })), adjustmentVersion: vi.fn(async () => 3) });
    expect(await svc(r).postAdjustment({ companyId: C, adjustmentId: T, version: 2, requestId: "rq", approvalToken: "tok-123456789" }))
      .toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "version", code: "stale" }] } });
    expect(r.adjustmentPost).toHaveBeenCalledTimes(1);
    const same = repoWith({ adjustmentPost: vi.fn(async () => ({ ok: false, code: "INVALID_APPROVER" })), adjustmentVersion: vi.fn(async () => 2) });
    expect(await svc(same).postAdjustment({ companyId: C, adjustmentId: T, version: 2, requestId: "rq", approvalToken: "tok-123456789" })).toMatchObject({ code: "INVALID_APPROVER" });
    const branch = repoWith({ adjustmentPost: vi.fn(async () => ({ ok: false, code: "INVALID_APPROVER", detail: { reason: "approver_branch" } })) });
    expect(await svc(branch).postAdjustment({ companyId: C, adjustmentId: T, version: 2, requestId: "rq", approvalToken: "tok-123456789" })).toMatchObject({ detail: { reason: "approver_branch" } });
    expect(branch.adjustmentVersion).not.toHaveBeenCalled();
  });
  it("approval: the permission follows the document type; a wrong or locked PIN is INVALID_APPROVER (with locked_until), never a token", async () => {
    const r = repoWith();
    const res = await svc(r).requestApproval({ companyId: C, approverMemberId: "m2", pin: "1234", context: { type: "stock_transfer", id: T, reason: "transfer_shortage" } });
    expect(r.approvalRequestV2).toHaveBeenLastCalledWith(C, "m2", "1234", "inventory.adjust", { type: "stock_transfer", id: T, reason: "transfer_shortage" });
    expect(res).toEqual({ ok: true, data: { token: "tok-123456789", expiresAt: "2026-12-03T10:02:00Z" }, warnings: [] });
    const bad = repoWith({ approvalRequestV2: vi.fn(async () => ok({ ok: false, code: "INVALID_APPROVER", locked_until: "2026-12-03T10:05:00Z" })) });
    expect(await svc(bad).requestApproval({ companyId: C, approverMemberId: "m2", pin: "0000", context: { type: "stock_write_off", id: T, reason: "post-v1" } }))
      .toEqual({ ok: false, code: "INVALID_APPROVER", detail: { locked_until: "2026-12-03T10:05:00Z" } });
  });
  it("the approver list leaves out the caller and everyone the RPC refuses for this document (I-7)", async () => {
    const r = repoWith({
      approvers: vi.fn(async () => [
        { memberId: "m1", email: "me@x", role: "branch_manager" }, { memberId: "m2", email: "boss@x", role: "owner" },
        { memberId: "m3", email: "poster@x", role: "branch_manager" }, { memberId: "m4", email: "appr@x", role: "branch_manager" },
      ]),
      people: vi.fn(async () => [
        { userId: "u1", memberId: "m1", email: "me@x", role: "branch_manager" }, { userId: "u3", memberId: "m3", email: "poster@x", role: "branch_manager" },
        { userId: "u4", memberId: "m4", email: "appr@x", role: "branch_manager" },
      ]),
    });
    expect((await svc(r).approvers(C, "b", { userIds: ["u1"] })).map((a) => a.memberId)).toEqual(["m2", "m3", "m4"]);
    // a reversal: the makers, the poster (user id) and the original approver (member id) took part
    expect((await svc(r).approvers(C, "b", { userIds: ["u1", "u3"], memberIds: ["m4"] })).map((a) => a.memberId)).toEqual(["m2"]);
  });
  it("count review preview: per line the current book and the difference that WILL be posted (counted − current), and whether it moved (I-5)", async () => {
    const r = repoWith({
      countLinesForPreview: vi.fn(async () => ({ status: "submitted", warehouseId: "w", lines: [
        { id: "l1", itemId: "i1", batchId: null, bookQty: "240", countedQty: "236" },
        { id: "l2", itemId: "i2", batchId: "b1", bookQty: "3", countedQty: "0" },
        { id: "l3", itemId: "i3", batchId: null, bookQty: "18", countedQty: null },
        { id: "l4", itemId: "i4", batchId: null, bookQty: "8", countedQty: "7.25" },
      ] })),
      balances: vi.fn(async () => [
        { itemId: "i1", batchId: null, qty: "238" }, { itemId: "i2", batchId: "b1", qty: "3" }, { itemId: "i4", batchId: null, qty: "8" },
      ]),
    });
    expect(await svc(r).countPreview(C, T)).toEqual([
      { lineId: "l1", currentQty: "238", diffQty: "-2", moved: true },
      { lineId: "l2", currentQty: "3", diffQty: "-3", moved: false },
      { lineId: "l3", currentQty: "0", diffQty: null, moved: true },
      { lineId: "l4", currentQty: "8", diffQty: "-0.75", moved: false },
    ]);
  });
  it("the review figures are read only once the count is submitted: never while counting is blind (m-h)", async () => {
    const balances = vi.fn(async () => []);
    const r = repoWith({ countLinesForPreview: vi.fn(async () => ({ status: "in_progress", warehouseId: "w", lines: [{ id: "l1", itemId: "i1", batchId: null, bookQty: "240", countedQty: "236" }] })), balances });
    expect(await svc(r).countPreview(C, T)).toEqual([]);
    expect(balances).not.toHaveBeenCalled();
  });
  it("send refuses a draft that changed since the page read it (another session saved it), before any send (m-e)", async () => {
    const r = repoWith({ transferUpdatedAt: vi.fn(async () => "2026-12-03T10:00:01Z") });
    expect(await svc(r).sendTransfer({ companyId: C, transferId: T, expectedUpdatedAt: "2026-12-03T10:00:00Z" })).toMatchObject({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "version", code: "stale" }] } });
    expect(r.transferSend).not.toHaveBeenCalled();
    expect(await svc(r).sendTransfer({ companyId: C, transferId: T, expectedUpdatedAt: "2026-12-03T10:00:01Z" })).toMatchObject({ ok: true });
    expect(r.transferSend).toHaveBeenCalledTimes(1);
  });
  it("a retried step that already happened is reported as done: count submit/post/cancel, opening undo (minor 1)", async () => {
    const nd = (status: string) => vi.fn(async () => ({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status } }));
    expect(await svc(repoWith({ countSubmit: nd("submitted") })).submitCount({ companyId: C, countId: T })).toMatchObject({ ok: true, data: { alreadyDone: true } });
    expect(await svc(repoWith({ countSubmit: nd("posted") })).submitCount({ companyId: C, countId: T })).toMatchObject({ ok: true });
    expect(await svc(repoWith({ countPost: nd("posted") })).postCount({ companyId: C, countId: T })).toMatchObject({ ok: true, data: { alreadyDone: true } });
    expect(await svc(repoWith({ countPost: nd("cancelled") })).postCount({ companyId: C, countId: T })).toMatchObject({ ok: false });
    expect(await svc(repoWith({ countCancel: nd("cancelled") })).cancelCount({ companyId: C, countId: T, reason: undefined })).toMatchObject({ ok: true });
    expect(await svc(repoWith({ openingStockUndo: nd("undone") })).undoOpening({ companyId: C, openingId: T, reason: "x" })).toMatchObject({ ok: true, data: { alreadyDone: true } });
  });
  it("a retried write-off cancel that finds the draft already cancelled is done, a posted one stays a refusal (final fix wave, UI minor 8)", async () => {
    const nd = (status: string) => vi.fn(async () => ({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status } }));
    expect(await svc(repoWith({ adjustmentCancel: nd("cancelled") })).cancelAdjustment({ companyId: C, adjustmentId: T, reason: undefined }))
      .toMatchObject({ ok: true, data: { id: T, status: "cancelled", alreadyDone: true } });
    expect(await svc(repoWith({ adjustmentCancel: nd("posted") })).cancelAdjustment({ companyId: C, adjustmentId: T, reason: undefined }))
      .toMatchObject({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "posted" } });
  });
  it("count record sends the object form with its request id; counted quantities stay text", async () => {
    const r = repoWith();
    await svc(r).recordCount({ companyId: C, countId: T, requestId: "rq", lines: [{ itemId: "i", countedQty: "0" }, { itemId: "j", batchId: "b", countedQty: "12.5" }] });
    expect(r.countRecord).toHaveBeenLastCalledWith(C, T, { request_id: "rq", lines: [{ item_id: "i", counted_qty: "0" }, { item_id: "j", batch_id: "b", counted_qty: "12.5" }] });
  });
  it("opening: a quantity over 3 decimals is refused per row (row from 1, field qty, code decimals) before the RPC; malformed numbers are the RPC's to name (minor 5)", async () => {
    const r = repoWith();
    const row = { warehouse_code: "MAIN", item_code: "SUG1", unit: "حبة", qty: "10", unit_cost: "1", batch_no: "", expiry_date: "" };
    const rows = [row, { ...row, qty: "1.2345" }, { ...row, qty: "1,5" }];
    expect(await svc(r).validateOpening({ companyId: C, rows })).toMatchObject({ ok: true, data: { valid: false, errors: [{ row: 2, field: "qty", code: "decimals" }] } });
    expect(r.openingStockValidate).not.toHaveBeenCalled();
    expect(await svc(r).applyOpening({ companyId: C, requestId: "rq", rows })).toMatchObject({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ row: 2, field: "qty", code: "decimals" }] } });
    expect(r.openingStockApply).not.toHaveBeenCalled();
    await svc(r).validateOpening({ companyId: C, rows: [row, { ...row, qty: "1,5" }] });
    expect(r.openingStockValidate).toHaveBeenCalledTimes(1);
  });
  it("opening rows: empty batch and expiry are left out; apply carries the request id", async () => {
    const r = repoWith();
    const row = { warehouse_code: "MAIN", item_code: "SUG1", unit: "حبة", qty: "10", unit_cost: "1180.5", batch_no: "", expiry_date: "" };
    await svc(r).applyOpening({ companyId: C, requestId: "rq", rows: [row] });
    expect(r.openingStockApply).toHaveBeenLastCalledWith(C, { request_id: "rq", rows: [{ warehouse_code: "MAIN", item_code: "SUG1", unit: "حبة", qty: "10", unit_cost: "1180.5" }] });
  });
});
