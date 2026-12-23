import { describe, expect, it } from "vitest";
import { customerMatches } from "../customer-search";

const c = { name: "مطعم السلام", code: "C-7", phone: "+249912345678", whatsapp: "+249999888777", is_active: true, is_cash_customer: false };
describe("the till's customer search", () => {
  it("by the WhatsApp number as by the phone, as stored or as written here; by a part of the name; by the whole code", () => {
    for (const term of ["999888", "0999888777", "+249999888777", "0912345678", "السلام", "C-7", ""]) expect(customerMatches(c, term), term).toBe(true);
    for (const term of ["0111", "C-", "Salam"]) expect(customerMatches(c, term), term).toBe(false);
  });
  it("an older cache without the WhatsApp key is searched by the phone; a stopped one and the cash customer are not shown", () => {
    const old = { ...c, whatsapp: undefined };
    expect(customerMatches(old, "0912345678")).toBe(true);
    expect(customerMatches(old, "999888")).toBe(false);
    expect(customerMatches({ ...c, is_active: false }, "")).toBe(false);
    expect(customerMatches({ ...c, is_cash_customer: true }, "")).toBe(false);
  });
});
