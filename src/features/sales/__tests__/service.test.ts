import { describe, expect, it, vi } from "vitest";
import { fail, ok } from "@/lib/actions/result";
import type { SalesRepo } from "../repository";
import { makeSalesService } from "../service";

vi.mock("../repository", () => ({ salesRepo: {} }));

const input = {
  companyId: "c", requestId: "r", warehouseId: "w",
  lines: [{ itemId: "i", itemUnitId: "u", qty: "2", unitPrice: "25" }],
  payments: [{ method: "cash" as const, amount: "50" }],
};

function repo(over: Partial<SalesRepo>): SalesRepo {
  return { ...over } as SalesRepo;
}

describe("confirmSale: one press or two make one invoice", () => {
  it("saves the draft then posts it", async () => {
    const postInvoice = vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-1" }));
    const svc = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft" })), postInvoice }));
    expect(await svc.confirmSale(input)).toEqual(ok({ id: "d", number: "INV-1" }));
    expect(postInvoice).toHaveBeenCalledTimes(1);
  });

  it("a replay that finds the invoice already posted is the same success, with no second post", async () => {
    const postInvoice = vi.fn();
    const svc = makeSalesService(repo({ saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: "INV-1", status: "posted" })), postInvoice }));
    expect(await svc.confirmSale(input)).toEqual(ok({ id: "d", number: "INV-1" }));
    expect(postInvoice).not.toHaveBeenCalled();
  });

  it("losing the race to the other press (DOCUMENT_NOT_DRAFT posted) is a success too", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft" })),
      postInvoice: vi.fn().mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "posted" })),
      invoice: vi.fn().mockResolvedValue({ number: "INV-1" }),
    }));
    expect(await svc.confirmSale(input)).toEqual(ok({ id: "d", number: "INV-1" }));
  });

  it("any other failure keeps the draft id for the form", async () => {
    const svc = makeSalesService(repo({
      saveInvoiceDraft: vi.fn().mockResolvedValue(ok({ id: "d", number: null, status: "draft" })),
      postInvoice: vi.fn().mockResolvedValue(fail("INSUFFICIENT_STOCK", { item: "i" })),
    }));
    expect(await svc.confirmSale(input)).toEqual(fail("INSUFFICIENT_STOCK", { item: "i", draftId: "d" }));
  });
});

describe("postReturn refunds the server's total", () => {
  it("retries once with the total the server computed", async () => {
    const postReturn = vi.fn()
      .mockResolvedValueOnce(fail("VALIDATION_FAILED", { errors: [{ field: "payments", code: "sum_mismatch", total: 24.99, paid: 25 }] }))
      .mockResolvedValueOnce(ok({ id: "r" }));
    const svc = makeSalesService(repo({ postReturn }));
    expect(await svc.postReturn("c", { request_id: "x", payments: [{ method: "cash", amount: 25 }] })).toEqual(ok({ id: "r" }));
    expect(postReturn.mock.calls[1][1]).toEqual({ request_id: "x", payments: [{ method: "cash", amount: 24.99 }] });
  });

  it("does not retry other validation errors", async () => {
    const postReturn = vi.fn().mockResolvedValue(fail("VALIDATION_FAILED", { errors: [{ field: "lines", code: "exceeds" }] }));
    const svc = makeSalesService(repo({ postReturn }));
    expect((await svc.postReturn("c", { payments: [{ method: "cash", amount: 25 }] })).ok).toBe(false);
    expect(postReturn).toHaveBeenCalledTimes(1);
  });
});
