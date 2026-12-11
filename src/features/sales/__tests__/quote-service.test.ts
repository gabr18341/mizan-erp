import { describe, expect, it, vi } from "vitest";
import { fail, ok } from "@/lib/actions/result";
import type { SalesRepo } from "../repository";
import { makeSalesService, quotePayload } from "../service";

vi.mock("../repository", () => ({ salesRepo: {} }));

const repo = (over: Partial<SalesRepo>) => ({ ...over }) as SalesRepo;
const base = { requestId: "r", branchId: "b", lines: [{ itemId: "i", itemUnitId: "u", qty: "2", unitPrice: "2650.5" }] };

describe("quotePayload: the p_quote of sales_quote_save", () => {
  it("a new quote: request id, branch, numbers as JSON numbers; no tax, no list unless chosen, no empty dates", () => {
    expect(quotePayload({ ...base, customerId: "c", currency: "SDG", quoteDate: "2027-01-14", validUntil: "", discount: "0" })).toEqual({
      request_id: "r", branch_id: "b", customer_id: "c", currency: "SDG", quote_date: "2027-01-14",
      lines: [{ item_id: "i", item_unit_id: "u", qty: 2, unit_price: 2650.5 }],
    });
  });
  it("a replace: its id, and a cleared end date or note is sent as null (cleared), not left as it was", () => {
    expect(quotePayload({ ...base, id: "q", validUntil: "", notes: "" })).toMatchObject({ id: "q", valid_until: null, notes: null });
    expect(quotePayload({ ...base, id: "q", validUntil: "2027-02-01", notes: "x", priceListId: "l", discount: "15.5" }))
      .toMatchObject({ valid_until: "2027-02-01", notes: "x", price_list_id: "l", discount: "15.5" });
  });
});

describe("the quote service calls", () => {
  it("saveQuote answers {id, number} with the save's warnings", async () => {
    const saveQuote = vi.fn().mockResolvedValue(ok({ id: "q", number: "QUOTE-MAIN-1", status: "draft", lines: [] }, [{ code: "CUSTOMER_LIST_INACTIVE" }]));
    const svc = makeSalesService(repo({ saveQuote }));
    expect(await svc.saveQuote("c", base)).toEqual(ok({ id: "q", number: "QUOTE-MAIN-1" }, [{ code: "CUSTOMER_LIST_INACTIVE" }]));
  });
  it("updateQuote sends {id, status} or {id, valid_until} and no lines (lines would be refused once accepted)", async () => {
    const saveQuote = vi.fn().mockResolvedValue(ok({ id: "q" }));
    const svc = makeSalesService(repo({ saveQuote }));
    await svc.updateQuote("c", "q", { status: "sent" });
    await svc.updateQuote("c", "q", { validUntil: "2027-03-01" });
    expect(saveQuote.mock.calls.map((c) => c[1])).toEqual([{ id: "q", status: "sent" }, { id: "q", valid_until: "2027-03-01" }]);
  });
  it("convertQuote: the uuid the RPC returns; a refusal as it came", async () => {
    const svc = makeSalesService(repo({ quoteToInvoice: vi.fn().mockResolvedValueOnce(ok("inv")).mockResolvedValueOnce(fail("DOCUMENT_NOT_DRAFT", { status: "rejected" })) }));
    expect(await svc.convertQuote("c", "q")).toEqual(ok({ invoiceId: "inv" }));
    expect(await svc.convertQuote("c", "q")).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "rejected" }));
  });
});
