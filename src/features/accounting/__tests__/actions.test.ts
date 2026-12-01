import { beforeEach, describe, expect, it, vi } from "vitest";

const repo = vi.hoisted(() => ({
  currentUserId: vi.fn<() => Promise<string | null>>(),
  exchangeRateSet: vi.fn(),
  voucherSaveDraft: vi.fn(),
  voucherPost: vi.fn(),
}));
vi.mock("../repository", () => ({ accountingRepo: repo }));

import { postExpenseAction, setExchangeRateAction } from "../actions";

const C = "11111111-1111-4111-8111-111111111111";

beforeEach(() => vi.resetAllMocks());

describe("accounting actions", () => {
  it("rejects an invalid rate before touching session or repo", async () => {
    const res = await setExchangeRateAction({ companyId: C, rate: "abc" });
    expect(res).toMatchObject({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "rate" }] } });
    expect(repo.currentUserId).not.toHaveBeenCalled();
  });

  it("returns NOT_AUTHENTICATED without a session", async () => {
    repo.currentUserId.mockResolvedValue(null);
    expect(await setExchangeRateAction({ companyId: C, rate: "2650" })).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(repo.exchangeRateSet).not.toHaveBeenCalled();
  });

  it("sends ٢٬٦٥٠ as 2650", async () => {
    repo.currentUserId.mockResolvedValue("u1");
    repo.exchangeRateSet.mockResolvedValue({ ok: true, data: { id: "r" }, warnings: [] });
    await setExchangeRateAction({ companyId: C, rate: "٢٬٦٥٠" });
    expect(repo.exchangeRateSet).toHaveBeenCalledWith(C, "USD", 2650);
  });

  it("passes RATE_STALE warnings through", async () => {
    repo.currentUserId.mockResolvedValue("u1");
    repo.voucherSaveDraft.mockResolvedValue({ ok: true, data: { id: C }, warnings: [] });
    const warn = { code: "RATE_STALE", detail: { currency: "USD" } };
    repo.voucherPost.mockResolvedValue({ ok: true, data: { id: C }, warnings: [warn] });
    const res = await postExpenseAction({ companyId: C, cashAccountId: C, categoryAccountId: C, amount: "5" });
    expect(res).toMatchObject({ ok: true, warnings: [warn] });
  });
});
