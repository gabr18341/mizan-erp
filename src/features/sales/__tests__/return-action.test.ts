import { beforeEach, describe, expect, it, vi } from "vitest";

// CI e2e (nav-n4a «a return opens its own document»): the return form's refund reached sales_return_post without a currency, which the
// RPC refuses for every method (payments/currency_invalid «عملة الدفعة غير صالحة»): no return could be recorded from the form.
const svc = vi.hoisted(() => ({ currentUserId: vi.fn(), postReturn: vi.fn() }));
vi.mock("../service", () => ({ salesService: svc }));

import { postReturnAction } from "../actions";

const CO = "11111111-1111-4111-8111-111111111111";
const REQ = "22222222-2222-4222-8222-222222222222";
const INV = "33333333-3333-4333-8333-333333333333";
const LINE = "44444444-4444-4444-8444-444444444444";
const BOX = "55555555-5555-4555-8555-555555555555";
const input = (refund: Record<string, unknown>) => ({ companyId: CO, requestId: REQ, invoiceId: INV, lines: [{ originalLineId: LINE, qty: "1" }], refund });

beforeEach(() => {
  vi.resetAllMocks();
  svc.currentUserId.mockResolvedValue("user");
  svc.postReturn.mockResolvedValue({ ok: true, data: { id: "r" }, warnings: [] });
});

describe("postReturnAction: the refund carries the invoice's currency", () => {
  it("a cash refund is sent with its box and its currency", async () => {
    await postReturnAction(input({ method: "cash", amount: "5000", currency: "SDG", cashAccountId: BOX }) as never);
    const payload = svc.postReturn.mock.calls[0][1] as { payments: unknown[] };
    expect(payload.payments).toEqual([{ method: "cash", amount: 5000, currency: "SDG", cash_account_id: BOX }]);
  });
  it("a refund off a USD customer's account is sent in USD", async () => {
    await postReturnAction(input({ method: "credit", amount: "12.5", currency: "USD" }) as never);
    const payload = svc.postReturn.mock.calls[0][1] as { payments: unknown[] };
    expect(payload.payments).toEqual([{ method: "credit", amount: 12.5, currency: "USD" }]);
  });
  it("a refund without a currency never reaches the server", async () => {
    const res = await postReturnAction(input({ method: "cash", amount: "5000", cashAccountId: BOX }) as never);
    expect(res.ok).toBe(false);
    expect(svc.postReturn).not.toHaveBeenCalled();
  });
});
