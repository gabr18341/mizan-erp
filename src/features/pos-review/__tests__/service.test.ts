import { describe, expect, it, vi } from "vitest";
import { ok } from "@/lib/actions/result";
import type { PosReviewRepo } from "../repository";
import { makePosReviewService, namedIds } from "../service";

vi.mock("../repository", () => ({ posReviewRepo: {} }));
vi.mock("@/features/sales/repository", () => ({ salesRepo: {} }));

const C = "c";
const device = { client_uuid: "c1", number: "T1-3", customer_id: null, lines: [{ item_id: "i1", item_unit_id: "u1", qty: "1", unit_price: "10" }], payments: [] };
const repo = (over: Partial<PosReviewRepo>) => ({ ...over }) as PosReviewRepo;
const sales = { customers: vi.fn(), warehouses: vi.fn() };

describe("posReviewService.resolve builds the corrected invoice on the server", () => {
  it("from the STORED device payload with only the person's changes", async () => {
    const resolve = vi.fn().mockResolvedValue(ok({ id: "x1", status: "resolved" }));
    const svc = makePosReviewService(repo({ issue: vi.fn().mockResolvedValue({ devicePayload: device }), resolve }), sales);
    await svc.resolve({ companyId: C, issueId: "x1", action: "retry", edits: { lines: [{ index: 0, itemId: "i2", itemUnitId: "u2", batchId: null }] } });
    expect(resolve).toHaveBeenCalledWith(C, "x1", "retry", { ...device, lines: [{ ...device.lines[0], item_id: "i2", item_unit_id: "u2" }] }, null);
  });

  it("edits that change nothing send no payload; a discard sends its trimmed reason", async () => {
    const resolve = vi.fn().mockResolvedValue(ok({}));
    const svc = makePosReviewService(repo({ issue: vi.fn().mockResolvedValue({ devicePayload: device }), resolve }), sales);
    await svc.resolve({ companyId: C, issueId: "x1", action: "retry", edits: { number: "T1-3" } });
    expect(resolve).toHaveBeenLastCalledWith(C, "x1", "retry", null, null);
    await svc.resolve({ companyId: C, issueId: "x1", action: "discard", reason: "  refunded  " });
    expect(resolve).toHaveBeenLastCalledWith(C, "x1", "discard", null, "refunded");
    // round 1: an accept carries its optional note; a retry never carries a text (m1)
    await svc.resolve({ companyId: C, issueId: "x1", action: "accept", reason: "ok by phone" });
    expect(resolve).toHaveBeenLastCalledWith(C, "x1", "accept", null, "ok by phone");
    await svc.resolve({ companyId: C, issueId: "x1", action: "retry", reason: "typed in the discard dialog" });
    expect(resolve).toHaveBeenLastCalledWith(C, "x1", "retry", null, null);
  });

  it("an issue the reader cannot see is NOT_FOUND, nothing is sent", async () => {
    const resolve = vi.fn();
    const svc = makePosReviewService(repo({ issue: vi.fn().mockResolvedValue(null), resolve }), sales);
    expect(await svc.resolve({ companyId: C, issueId: "x1", action: "retry", edits: { customerId: null } })).toEqual({ ok: false, code: "NOT_FOUND" });
    expect(resolve).not.toHaveBeenCalled();
  });

  it("a retry's pickers: SDG customers and the branch's sales warehouse", async () => {
    sales.customers.mockResolvedValue([{ id: "k1", name: "أحمد", code: "C1", currency: "SDG", isCash: false }, { id: "k2", name: "x", code: "C2", currency: "USD", isCash: false }]);
    sales.warehouses.mockResolvedValue([{ id: "w0", branchId: "b2", isDefaultSales: true }, { id: "w1", branchId: "b1" }, { id: "w2", branchId: "b1", isDefaultSales: true }]);
    const svc = makePosReviewService(repo({}), sales);
    sales.customers.mockResolvedValueOnce([{ id: "k1", name: "أحمد", code: "C1", currency: "SDG", isCash: false, whatsapp: "+249999888777", nameEn: "Ahmed" }]);
    expect((await svc.retryRefs(C, "b1")).customers[0].keywords).toBe("+249999888777 0999888777 Ahmed");
    expect(await svc.retryRefs(C, "b1")).toEqual({ customers: [{ id: "k1", label: "أحمد (C1)", isCash: false }], warehouseId: "w2" });
  });

  it("names what a document refers to", () => {
    expect(namedIds({ customer_id: "k1", counter_account_id: "a1", lines: [{ item_id: "i1", batch_id: "b1" }, { item_id: "i2" }, null] }))
      .toEqual({ items: ["i1", "i2"], customers: ["k1"], batches: ["b1"], accounts: ["a1"] });
  });
});
