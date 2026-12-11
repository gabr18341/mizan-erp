import { beforeEach, describe, expect, it, vi } from "vitest";
import { fail, ok, toActionError } from "@/lib/actions/result";

// The quote actions (Task 9): zod first, then the session, then exactly one service call; the service's payload of sales_quote_save and its
// answers; every code the quote RPCs raise reaches the screen as itself (toActionError), never as UNKNOWN.
const svc = vi.hoisted(() => ({ currentUserId: vi.fn(), saveQuote: vi.fn(), updateQuote: vi.fn(), convertQuote: vi.fn() }));
vi.mock("../service", () => ({ salesService: svc }));
vi.mock("server-only", () => ({}));

import { convertQuoteAction, extendQuoteAction, saveQuoteAction, setQuoteStatusAction } from "../quote-actions";

const CO = "11111111-1111-4111-8111-111111111111";
const REQ = "22222222-2222-4222-8222-222222222222";
const BR = "33333333-3333-4333-8333-333333333333";
const ITEM = "44444444-4444-4444-8444-444444444444";
const UNIT = "55555555-5555-4555-8555-555555555555";
const Q = "66666666-6666-4666-8666-666666666666";
const line = (unitPrice: string, qty = "2") => ({ itemId: ITEM, itemUnitId: UNIT, qty, unitPrice });
const input = (extra: Record<string, unknown> = {}) => ({ requestId: REQ, branchId: BR, lines: [line("5000")], ...extra });

beforeEach(() => {
  vi.resetAllMocks();
  svc.currentUserId.mockResolvedValue("user");
  svc.saveQuote.mockResolvedValue(ok({ id: Q, number: "QUOTE-MAIN-1" }));
  svc.updateQuote.mockResolvedValue(ok(null));
  svc.convertQuote.mockResolvedValue(ok({ invoiceId: Q }));
});

describe("saveQuoteAction", () => {
  it("sends the parsed quote (Arabic digits read, the request id kept) to one service call", async () => {
    const res = await saveQuoteAction(CO, input({ lines: [line("٢٬٦٥٠")], discount: "10", validUntil: "2027-02-01" }) as never);
    expect(res).toEqual(ok({ id: Q, number: "QUOTE-MAIN-1" }));
    expect(svc.saveQuote).toHaveBeenCalledTimes(1);
    const [company, sent] = svc.saveQuote.mock.calls[0];
    expect(company).toBe(CO);
    expect(sent).toMatchObject({ requestId: REQ, branchId: BR, discount: "10", validUntil: "2027-02-01", lines: [{ itemId: ITEM, itemUnitId: UNIT, qty: "2", unitPrice: "2650" }] });
  });
  it.each([["-5"], ["1.23456"], ["abc"]])("a typed price %s never reaches the server", async (price) => {
    const res = await saveQuoteAction(CO, input({ lines: [line(price)] }) as never);
    expect(res.ok).toBe(false);
    if (!res.ok) expect(res.code).toBe("VALIDATION_FAILED");
    expect(svc.saveQuote).not.toHaveBeenCalled();
  });
  it("a price of 0 is a price (a free item on a quote)", async () => {
    expect((await saveQuoteAction(CO, input({ lines: [line("0")] }) as never)).ok).toBe(true);
  });
  it("no lines, more than 200, no branch, or a bad date are refused before the server", async () => {
    for (const bad of [input({ lines: [] }), input({ lines: Array.from({ length: 201 }, () => line("1")) }), { ...input(), branchId: "x" }, input({ validUntil: "01/02/2027" })]) {
      expect((await saveQuoteAction(CO, bad as never)).ok).toBe(false);
    }
    expect(svc.saveQuote).not.toHaveBeenCalled();
  });
  it("signed out: NOT_AUTHENTICATED, nothing sent", async () => {
    svc.currentUserId.mockResolvedValue(null);
    expect(await saveQuoteAction(CO, input() as never)).toEqual(fail("NOT_AUTHENTICATED"));
    expect(svc.saveQuote).not.toHaveBeenCalled();
  });
  it("the server's refusal is handed back as it is", async () => {
    svc.saveQuote.mockResolvedValue(fail("DOCUMENT_NOT_DRAFT", { status: "accepted" }));
    expect(await saveQuoteAction(CO, input({ id: Q }) as never)).toEqual(fail("DOCUMENT_NOT_DRAFT", { status: "accepted" }));
  });
});

describe("setQuoteStatusAction / extendQuoteAction / convertQuoteAction", () => {
  it("a status: sent, accepted or rejected only (converted is the conversion's, draft is not a way back)", async () => {
    await setQuoteStatusAction(CO, Q, "accepted");
    expect(svc.updateQuote).toHaveBeenCalledWith(CO, Q, { status: "accepted" });
    for (const s of ["converted", "draft"]) expect((await setQuoteStatusAction(CO, Q, s as never)).ok).toBe(false);
    expect(svc.updateQuote).toHaveBeenCalledTimes(1);
  });
  it("an extension sends the new date only", async () => {
    await extendQuoteAction(CO, Q, "2027-03-01");
    expect(svc.updateQuote).toHaveBeenCalledWith(CO, Q, { validUntil: "2027-03-01" });
    expect((await extendQuoteAction(CO, Q, "")).ok).toBe(false);
  });
  it("a conversion: the draft invoice's id; the expired refusal comes back with its field", async () => {
    expect(await convertQuoteAction(CO, Q)).toEqual(ok({ invoiceId: Q }));
    svc.convertQuote.mockResolvedValue(fail("VALIDATION_FAILED", { errors: [{ field: "valid_until", code: "expired" }] }));
    expect(await convertQuoteAction(CO, Q)).toEqual(fail("VALIDATION_FAILED", { errors: [{ field: "valid_until", code: "expired" }] }));
    expect((await convertQuoteAction(CO, "not-a-uuid")).ok).toBe(false);
  });
});

describe("every code the quote RPCs raise is a known code (toActionError), never UNKNOWN", () => {
  // sales_quote_save / sales_quote_to_invoice (migration 20270112000002) and share_link_create for a quote (20270113000021)
  it.each(["INSUFFICIENT_PERMISSION", "BRANCH_OUT_OF_SCOPE", "SUBSCRIPTION_READ_ONLY", "NOT_FOUND", "DOCUMENT_NOT_DRAFT", "DUPLICATE", "VALIDATION_FAILED"])("%s", (code) => {
    const mapped = toActionError({ message: code, code: "P0001", details: JSON.stringify({ status: "converted" }) });
    expect(mapped.code).toBe(code);
    expect(mapped.detail).toEqual({ status: "converted" });
  });
});
