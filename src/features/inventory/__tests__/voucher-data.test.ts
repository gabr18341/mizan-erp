import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ rpc: vi.fn(), from: vi.fn() }));
const svcMock = vi.hoisted(() => ({ currentUserId: vi.fn<() => Promise<string | null>>() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc: db.rpc, from: db.from, auth: { getClaims: async () => ({ data: { claims: { sub: "u1" } }, error: null }) } }) }));

import { stockRepo } from "../repository";
import { makeStockService } from "../service";
import type { InventoryRepo, StockRepo } from "../repository";
import { itemCostQuerySchema, OVERRIDABLE, voucherCancelSchema, voucherPostSchema, voucherReasonSchema, voucherSaveSchema } from "../schemas";
import { readVoucherDetail, readVoucherList, readVoucherReasons } from "../voucher-read";

const C = "11111111-1111-4111-8111-111111111111";
const W = "22222222-2222-4222-8222-222222222222";
const R = "33333333-3333-4333-8333-333333333333";
const I = "44444444-4444-4444-8444-444444444444";
const U = "55555555-5555-4555-8555-555555555555";
const B = "66666666-6666-4666-8666-666666666666";
const ok = <T,>(data: T) => ({ ok: true as const, data, warnings: [] });
const fail = (code: string, detail?: unknown) => ({ ok: false as const, code, detail });
beforeEach(() => vi.resetAllMocks());

describe("the voucher schemas (only what is malformed is refused here; the rules are the RPCs')", () => {
  const base = { companyId: C, direction: "issue", warehouseId: W, reasonId: R, lines: [{ itemId: I, unitId: U, qty: "3" }] };
  it("accepts a plain draft, refuses no lines, a bad quantity and an unknown direction", () => {
    expect(voucherSaveSchema.safeParse(base).success).toBe(true);
    expect(voucherSaveSchema.safeParse({ ...base, lines: [] }).success).toBe(false);
    for (const qty of ["1,5", "-1", "0", "", "1e3"]) expect(voucherSaveSchema.safeParse({ ...base, lines: [{ itemId: I, unitId: U, qty }] }).success).toBe(false);
    expect(voucherSaveSchema.safeParse({ ...base, direction: "transfer" }).success).toBe(false);
  });
  it("a cost is a plain decimal with at most 6 decimals", () => {
    const withCost = (unitCost: string) => voucherSaveSchema.safeParse({ ...base, direction: "receipt", lines: [{ itemId: I, unitId: U, qty: "3", unitCost }] }).success;
    expect(withCost("26.5")).toBe(true);
    expect(withCost("26,5")).toBe(false);
    expect(withCost("1.1234567")).toBe(false);
    expect(withCost("-1")).toBe(false);
  });
  it("post needs a request id; cancel's reason is optional", () => {
    expect(voucherPostSchema.safeParse({ companyId: C, voucherId: W }).success).toBe(false);
    expect(voucherPostSchema.safeParse({ companyId: C, voucherId: W, requestId: R }).success).toBe(true);
    expect(voucherCancelSchema.safeParse({ companyId: C, voucherId: W }).success).toBe(true);
  });
  it("a new reason needs a direction and an Arabic name; an edit may send one field; null clears", () => {
    expect(voucherReasonSchema.safeParse({ companyId: C, direction: "issue", nameAr: "عينات" }).success).toBe(true);
    expect(voucherReasonSchema.safeParse({ companyId: C, nameAr: "عينات" }).success).toBe(false);
    expect(voucherReasonSchema.safeParse({ companyId: C, direction: "issue" }).success).toBe(false);
    expect(voucherReasonSchema.safeParse({ companyId: C, id: R, isActive: false }).success).toBe(true);
    expect(voucherReasonSchema.safeParse({ companyId: C, id: R, accountId: null, nameEn: null }).success).toBe(true);
  });
  it("the cost query is two ids", () => {
    expect(itemCostQuerySchema.safeParse({ company: C, item: I }).success).toBe(true);
    expect(itemCostQuerySchema.safeParse({ company: C }).success).toBe(false);
  });
  it("inventory.voucher.post is one of the permissions the owner may switch per role", () => {
    expect(OVERRIDABLE).toContain("inventory.voucher.post");
  });
});

describe("stockRepo voucher RPCs: exact argument names", () => {
  it("calls each RPC with its catalog arguments", async () => {
    db.rpc.mockResolvedValue({ data: {}, error: null });
    await stockRepo.voucherList(C, { direction: "issue" });
    expect(db.rpc).toHaveBeenLastCalledWith("stock_voucher_list", { p_company_id: C, p_filters: { direction: "issue" } });
    await stockRepo.voucherGet(C, W);
    expect(db.rpc).toHaveBeenLastCalledWith("stock_voucher_get", { p_company_id: C, p_voucher_id: W });
    await stockRepo.voucherSaveDraft(C, { a: 1 });
    expect(db.rpc).toHaveBeenLastCalledWith("stock_voucher_save_draft", { p_company_id: C, p_voucher: { a: 1 } });
    await stockRepo.voucherPost(C, W, R);
    expect(db.rpc).toHaveBeenLastCalledWith("stock_voucher_post", { p_company_id: C, p_voucher_id: W, p_request_id: R });
    await stockRepo.voucherCancel(C, W, "خطأ");
    expect(db.rpc).toHaveBeenLastCalledWith("stock_voucher_cancel", { p_company_id: C, p_voucher_id: W, p_reason: "خطأ" });
    await stockRepo.voucherCancel(C, W, null);
    expect(db.rpc).toHaveBeenLastCalledWith("stock_voucher_cancel", { p_company_id: C, p_voucher_id: W });
    await stockRepo.voucherReasonList(C, {});
    expect(db.rpc).toHaveBeenLastCalledWith("stock_voucher_reason_list", { p_company_id: C, p_filters: {} });
    await stockRepo.voucherReasonUpsert(C, { name_ar: "x" });
    expect(db.rpc).toHaveBeenLastCalledWith("stock_voucher_reason_upsert", { p_company_id: C, p_reason: { name_ar: "x" } });
  });
});

function repoWith(over: Record<string, unknown> = {}) {
  const r = {
    voucherSaveDraft: vi.fn(async () => ok({ id: "v" })), voucherPost: vi.fn(async () => ok({ status: "posted" })), voucherCancel: vi.fn(async () => ok({ status: "cancelled" })),
    voucherReasonUpsert: vi.fn(async () => ok({ id: "r" })), ...over,
  };
  return r as unknown as StockRepo & typeof r;
}
const svc = (r: StockRepo) => makeStockService(r, {} as InventoryRepo);
void svcMock;

describe("stockService voucher payloads", () => {
  const line = { itemId: I, unitId: U, qty: "3", batchId: B, batchNo: "LB1", expiryDate: "2027-01-31", unitCost: "9" };
  it("an issue sends the batch id and drops receipt-only fields", async () => {
    const r = repoWith();
    await svc(r).saveVoucher({ companyId: C, requestId: R, direction: "issue", warehouseId: W, reasonId: R, lines: [line] } as never);
    expect(r.voucherSaveDraft).toHaveBeenLastCalledWith(C, { request_id: R, direction: "issue", warehouse_id: W, reason_id: R, lines: [{ item_id: I, unit_id: U, qty: "3", batch_id: B }] });
  });
  it("a receipt sends batch number, expiry and cost and drops the batch id", async () => {
    const r = repoWith();
    await svc(r).saveVoucher({ companyId: C, requestId: R, direction: "receipt", warehouseId: W, reasonId: R, note: "ن", lines: [line] } as never);
    expect(r.voucherSaveDraft).toHaveBeenLastCalledWith(C, {
      request_id: R, direction: "receipt", warehouse_id: W, reason_id: R, note: "ن", lines: [{ item_id: I, unit_id: U, qty: "3", batch_no: "LB1", expiry_date: "2027-01-31", unit_cost: "9" }],
    });
  });
  it("an edit sends the id and no request id", async () => {
    const r = repoWith();
    await svc(r).saveVoucher({ companyId: C, id: W, requestId: R, direction: "issue", warehouseId: W, reasonId: R, lines: [{ itemId: I, unitId: U, qty: "1" }] } as never);
    const sent = (r.voucherSaveDraft.mock.calls as unknown as [string, Record<string, unknown>][]).at(-1)?.[1] ?? {};
    expect(sent.id).toBe(W);
    expect(sent).not.toHaveProperty("request_id");
  });
  it("a retry after a lost answer finds it posted or cancelled: that is done, not an error", async () => {
    const posted = repoWith({ voucherPost: vi.fn(async () => fail("DOCUMENT_NOT_DRAFT", { status: "posted" })) });
    expect(await svc(posted).postVoucher({ companyId: C, voucherId: W, requestId: R })).toMatchObject({ ok: true, data: { alreadyDone: true, status: "posted" } });
    const other = repoWith({ voucherPost: vi.fn(async () => fail("DOCUMENT_NOT_DRAFT", { status: "cancelled" })) });
    expect(await svc(other).postVoucher({ companyId: C, voucherId: W, requestId: R })).toMatchObject({ ok: false, code: "DOCUMENT_NOT_DRAFT" });
    const cancelled = repoWith({ voucherCancel: vi.fn(async () => fail("DOCUMENT_NOT_DRAFT", { status: "cancelled" })) });
    expect(await svc(cancelled).cancelVoucher({ companyId: C, voucherId: W, reason: undefined })).toMatchObject({ ok: true, data: { alreadyDone: true } });
  });
  it("RPC refusals come back unchanged", async () => {
    const r = repoWith({ voucherPost: vi.fn(async () => fail("INSUFFICIENT_STOCK", { item_id: I })) });
    expect(await svc(r).postVoucher({ companyId: C, voucherId: W, requestId: R })).toEqual(fail("INSUFFICIENT_STOCK", { item_id: I }));
  });
  it("a reason edit sends only what the person changed; a new one carries its direction", async () => {
    const r = repoWith();
    await svc(r).saveVoucherReason({ companyId: C, id: R, accountId: null } as never);
    expect(r.voucherReasonUpsert).toHaveBeenLastCalledWith(C, { id: R, account_id: null });
    await svc(r).saveVoucherReason({ companyId: C, direction: "receipt", nameAr: "زيادة" } as never);
    expect(r.voucherReasonUpsert).toHaveBeenLastCalledWith(C, { direction: "receipt", name_ar: "زيادة" });
  });
});

describe("the readers never let a cost key through without cost_visible", () => {
  const rows = [{ id: "v1", number: "ISS-1", direction: "issue", status: "posted", total_cost: "84500.000000", lines: 2 }];
  it("list: no cost visible = no totalCost key, even if the answer carried one", () => {
    expect(readVoucherList({ rows, has_more: false, cost_visible: false }).rows[0]).not.toHaveProperty("totalCost");
    expect(readVoucherList({ rows, has_more: false }).rows[0]).not.toHaveProperty("totalCost");
    expect(readVoucherList({ rows, has_more: false, cost_visible: true }).rows[0].totalCost).toBe("84500");
  });
  const doc = (visible: boolean) => ({
    cost_visible: visible, total_cost: "100.5", voucher: { id: "v1", number: "RCT-1", direction: "receipt", status: "posted" },
    lines: [{ line_id: "l1", item_id: I, qty: "2.000", unit_cost: "50.250000", cost_amount: "100.5", cost_known: true, batches: [] }],
  });
  it("detail: cost keys only for a cost holder; the flag costKnown is never an amount", () => {
    const without = readVoucherDetail(doc(false) as never);
    expect(without?.costVisible).toBe(false);
    expect(without).not.toHaveProperty("totalCost");
    expect(without?.lines[0]).not.toHaveProperty("unitCost");
    expect(without?.lines[0]).not.toHaveProperty("costAmount");
    expect(JSON.stringify(without)).not.toContain("50.25");
    const withCost = readVoucherDetail(doc(true) as never);
    expect(withCost?.lines[0]).toMatchObject({ unitCost: "50.25", costAmount: "100.5", qty: "2" });
    expect(withCost?.totalCost).toBe("100.5");
  });
  it("an answer without a voucher is null (not found)", () => {
    expect(readVoucherDetail({} as never)).toBeNull();
  });
  it("reasons: the account keys exist only when the RPC gave them", () => {
    const [a, b] = readVoucherReasons({ reasons: [{ id: "r1", direction: "issue", name_ar: "عينات", is_active: true, account_mapped: true, usable: true }, { id: "r2", direction: "receipt", name_ar: "زيادة", is_active: false, account_mapped: false, usable: false, account_id: null, account_code: null }] } as never);
    expect(a).not.toHaveProperty("accountId");
    expect(b).toHaveProperty("accountId", null);
    expect(b.isActive).toBe(false);
  });
});

describe("the cost surface: stockRepo.hasPermission and stockService.itemAverageCost", () => {
  it("hasPermission asks my_effective_permissions for the company and looks for the exact key", async () => {
    db.rpc.mockResolvedValue({ data: { permissions: ["inventory.voucher", "inventory.cost.view"] }, error: null });
    expect(await stockRepo.hasPermission(C, "inventory.cost.view")).toBe(true);
    expect(db.rpc).toHaveBeenLastCalledWith("my_effective_permissions", { p_company_id: C });
    expect(await stockRepo.hasPermission(C, "inventory.cost")).toBe(false);
    db.rpc.mockResolvedValue({ data: { permissions: [] }, error: null });
    expect(await stockRepo.hasPermission(C, "inventory.cost.view")).toBe(false);
    db.rpc.mockResolvedValue({ data: null, error: null });
    expect(await stockRepo.hasPermission(C, "inventory.cost.view")).toBe(false);
  });
  it("hasPermission never answers true on a failed read (the read error is thrown)", async () => {
    db.rpc.mockResolvedValue({ data: null, error: { message: "NOT_A_MEMBER", code: "P0001" } });
    await expect(stockRepo.hasPermission(C, "inventory.cost.view")).rejects.toBeDefined();
  });

  const inv = (costs: Map<string, { avg: string; last: string | null }>) => ({ itemCosts: vi.fn(async () => costs) }) as unknown as InventoryRepo & { itemCosts: ReturnType<typeof vi.fn> };
  const stockRepoWith = (has: boolean) => ({ hasPermission: vi.fn(async () => has) }) as unknown as StockRepo & { hasPermission: ReturnType<typeof vi.fn> };

  it("without inventory.cost.view: refused as cost_restricted, and the costs are never read", async () => {
    const i = inv(new Map([[I, { avg: "1850", last: "1900" }]]));
    const res = await makeStockService(stockRepoWith(false), i).itemAverageCost(C, I);
    expect(res).toEqual({ ok: false, code: "INSUFFICIENT_PERMISSION", detail: { code: "cost_restricted" } });
    expect(i.itemCosts).not.toHaveBeenCalled();
  });
  it("a holder gets the average per base unit; an item with no known cost gets null (average 0 and no last cost)", async () => {
    const costs = new Map([[I, { avg: "1850", last: "1900" }], [W, { avg: "0", last: null }]]);
    const svcH = makeStockService(stockRepoWith(true), inv(costs));
    expect(await svcH.itemAverageCost(C, I)).toMatchObject({ ok: true, data: { avgCostBase: "1850" } });
    expect(await svcH.itemAverageCost(C, W)).toMatchObject({ ok: true, data: { avgCostBase: null } });
  });
  it("an item id of another company has no cost row under RLS: null, never a figure", async () => {
    const i = inv(new Map());
    expect(await makeStockService(stockRepoWith(true), i).itemAverageCost(C, R)).toMatchObject({ ok: true, data: { avgCostBase: null } });
    expect(i.itemCosts).toHaveBeenCalledWith(C, [R]);
  });
});
