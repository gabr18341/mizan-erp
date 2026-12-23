import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { cashConfirmSchema } from "../cash-confirm-schema";
import { checkedPost, confirmOf, negativeCash } from "../negative-cash";
import { fail, ok, toActionError } from "../result";

const BOX = "11111111-1111-4111-8111-111111111111", BANK = "22222222-2222-4222-8222-222222222222";
const one = { field: "cash_account_id", code: "balance_negative", cash_account_id: BOX, name: "خزينة الدولار", kind: "cash", currency: "USD", balance_before: 0, amount: 75.5, balance_after: -75.5 };
const blind = { field: "cash_account_id", code: "balance_negative", cash_account_id: BANK, name: "بنك", kind: "bank", currency: "SDG" };

describe("what the refusal asks about", () => {
  it("each account with its figures; none for a member who may not see them", () => {
    // as PostgREST gives it
    const e = toActionError({ message: "VALIDATION_FAILED", code: "P0001", details: JSON.stringify({ errors: [one, blind] }) });
    expect(negativeCash(fail(e.code, e.detail))).toEqual([
      { cashAccountId: BOX, name: "خزينة الدولار", kind: "cash", currency: "USD", figures: { before: 0, amount: 75.5, after: -75.5 } },
      { cashAccountId: BANK, name: "بنك", kind: "bank", currency: "SDG", figures: null },
    ]);
  });
  it("nothing for any other answer, and nothing when it is refused for something else too", () => {
    for (const r of [undefined, ok({}), fail("VALIDATION_FAILED"), fail("VALIDATION_FAILED", { errors: [] }), fail("VALIDATION_FAILED", { errors: [one, { field: "amount", code: "invalid" }] }),
      fail("NOT_FOUND", { errors: [one] }), fail("VALIDATION_FAILED", { errors: [{ field: "cash_account_id", code: "inactive" }] })]) expect(negativeCash(r)).toBeNull();
  });
});

describe("the call", () => {
  it("his yes carries the figures he was shown, through the action's schema to the options", () => {
    const yes = confirmOf(negativeCash(fail("VALIDATION_FAILED", { errors: [one, blind] }))!);
    expect(yes).toEqual([{ cashAccountId: BOX, balanceAfter: -75.5 }, { cashAccountId: BANK }]);
    expect(checkedPost("c", "voucher_post", { voucher_id: "v", gone: undefined }, cashConfirmSchema.parse(yes))).toEqual({
      p_company_id: "c", p_action: "voucher_post", p_args: { voucher_id: "v" },
      p_options: { confirm_negative_cash: true, accounts: [{ cash_account_id: BOX, balance_after: -75.5 }, { cash_account_id: BANK }] },
    });
  });
  it("no yes, no options: the database asks", () => {
    expect(checkedPost("c", "voucher_post", {}).p_options).toEqual({});
    expect(checkedPost("c", "voucher_post", {}, []).p_options).toEqual({});
  });
});

it("both languages have every sentence of it", () => {
  for (const m of [ar, en]) {
    expect(Object.keys(m.negativeCash).sort()).toEqual(["after", "again", "amount", "audited", "back", "bank", "before", "cash", "confirm", "title"]);
    expect(m.errors.form.cash_account_id.balance_negative && m.errors.fieldAt.cash_account_id.balance_negative && m.settings.audit.actions.negative_cash_confirmed).toBeTruthy();
  }
});
