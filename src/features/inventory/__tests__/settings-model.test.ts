import { describe, expect, it } from "vitest";
import { reasonAccountOptions, reasonChanges, shownValue } from "../components/settings/settings-model";

// N-3: two settings changes in flight. Each control keeps its own asked value until the server's answer for IT arrives, so a page read
// that another change caused (which does not carry this one yet) never shows this control's old value.
describe("shownValue: one control's asked value against the server's", () => {
  it("nothing asked: the server's value", () => {
    expect(shownValue(true, undefined)).toBe(true);
  });
  it("in flight: the asked value, whatever the server says meanwhile", () => {
    expect(shownValue(true, { value: false, serverWas: true, inFlight: true })).toBe(false);
    expect(shownValue(false, { value: false, serverWas: true, inFlight: true })).toBe(false);
  });
  it("saved, but the page read so far is older (another control's refresh): still the asked value", () => {
    expect(shownValue(true, { value: false, serverWas: true, inFlight: false })).toBe(false);
  });
  it("saved, and the server's value moved: the server's value (its own refresh landed)", () => {
    expect(shownValue(false, { value: false, serverWas: true, inFlight: false })).toBe(false);
    // a later change by someone else is shown too
    expect(shownValue(true, { value: false, serverWas: false, inFlight: false })).toBe(true);
  });
});

describe("reasons settings model", () => {
  const acc = (o: Record<string, unknown>) => ({ id: "a", code: "5310", nameAr: "حساب", nameEn: null, isGroup: false, isActive: true, currency: "SDG", isControl: false, isCashBox: false, systemKey: null, ...o });
  it("the account picker leaves out what the database can never accept, sorted by code", () => {
    const list = reasonAccountOptions([
      acc({ id: "1", code: "5320" }), acc({ id: "2", code: "5310" }), acc({ id: "g", isGroup: true }), acc({ id: "s", isActive: false }), acc({ id: "u", currency: "USD" }),
      acc({ id: "c", isControl: true }), acc({ id: "b", isCashBox: true }), acc({ id: "k", systemKey: "cash_main" }), acc({ id: "l", systemKey: "inventory_loss", code: "5400" }),
    ]);
    expect(list.map((a) => a.id)).toEqual(["2", "1", "l"]);
    expect(list[0]).toEqual({ id: "2", code: "5310", nameAr: "حساب", nameEn: null });
  });
  const row = { nameAr: "عينات", nameEn: "Samples" as string | null, accountId: "a1" as string | null };
  it("an edit sends only the changed fields, nothing when nothing changed", () => {
    expect(reasonChanges(row, { nameAr: "عينات", nameEn: "Samples", accountId: "a1" })).toEqual({});
    expect(reasonChanges(row, { nameAr: " عينات ومجاملات ", nameEn: "Samples", accountId: "a1" })).toEqual({ nameAr: "عينات ومجاملات" });
    expect(reasonChanges(row, { nameAr: "عينات", nameEn: "", accountId: "a1" })).toEqual({ nameEn: null });
    expect(reasonChanges(row, { nameAr: "عينات", nameEn: "Samples", accountId: "" })).toEqual({ accountId: null });
    expect(reasonChanges({ nameAr: "x", nameEn: null }, { nameAr: "x", nameEn: "", accountId: "" })).toEqual({});
  });
});
