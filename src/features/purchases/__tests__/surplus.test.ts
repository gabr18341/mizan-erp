import { describe, expect, it, vi } from "vitest";
import { fail, ok, toActionError } from "@/lib/actions/result";
import { askSurplus, surplusOf } from "../surplus";

const refusal = (owed: number, surplus: number) => fail("VALIDATION_FAILED", { errors: [{ field: "amount", code: "exceeds_owed", currency: "SDG", owed, surplus }] });

describe("what the refusal asks about", () => {
  it("the debt, the payment and the surplus, as PostgREST gives them", () => {
    const e = toActionError({ message: "VALIDATION_FAILED", code: "P0001", details: '{"errors": [{"code": "exceeds_owed", "owed": 1000.00, "field": "amount", "surplus": 8000.0000, "currency": "SDG"}]}' });
    expect(surplusOf(fail(e.code, e.detail))).toEqual({ owed: "1000.00", paid: "9000.00", surplus: "8000.00", currency: "SDG" });
  });
  it("a surplus of four decimals (dollars settled by pounds) is rounded up: the yes covers it", () => {
    expect(surplusOf(refusal(62.2667, 37.7333))).toEqual({ owed: "62.26", paid: "100.00", surplus: "37.74", currency: "SDG" });
    expect(surplusOf(refusal(0, 0.0001))).toMatchObject({ surplus: "0.01" });
  });
  it("nothing for any other answer, nor beside another refusal, nor without figures", () => {
    const one = { field: "amount", code: "exceeds_owed", currency: "SDG", owed: 0, surplus: 5 };
    for (const r of [undefined, ok({}), fail("NOT_FOUND", { errors: [one] }), fail("VALIDATION_FAILED"), fail("VALIDATION_FAILED", { errors: [one, { field: "reference", code: "invalid" }] }),
      fail("VALIDATION_FAILED", { errors: [{ field: "amount", code: "surplus_unconfirmed" }] })]) expect(surplusOf(r)).toBeNull();
  });
});

describe("asking", () => {
  it("a yes sends the same press again with the figure he was shown; a larger one by then is asked again", async () => {
    const send = vi.fn().mockResolvedValueOnce(refusal(1000, 8000)).mockResolvedValueOnce(refusal(0, 9000)).mockResolvedValueOnce(ok({ number: "PAY-1" }));
    const ask = vi.fn().mockResolvedValue(true);
    expect(await askSurplus(send, ask)({ requestId: "r", amount: "9000" })).toMatchObject({ ok: true });
    expect(send.mock.calls.map(([i]) => i)).toEqual([{ requestId: "r", amount: "9000" }, { requestId: "r", amount: "9000", confirmSurplus: "8000.00" }, { requestId: "r", amount: "9000", confirmSurplus: "9000.00" }]);
    expect(ask.mock.calls.map(([s, again]) => [s.surplus, again])).toEqual([["8000.00", false], ["9000.00", true]]);
  });
  it("«ارجع» sends nothing more and gives the refusal back", async () => {
    const send = vi.fn().mockResolvedValue(refusal(1000, 8000));
    expect(await askSurplus(send, async () => false)({})).toMatchObject({ ok: false });
    expect(send).toHaveBeenCalledTimes(1);
  });
  it("no surplus, no question", async () => {
    const ask = vi.fn();
    await askSurplus(async () => ok({}), ask)({});
    expect(ask).not.toHaveBeenCalled();
  });
});
