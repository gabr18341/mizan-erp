import { describe, expect, it } from "vitest";
import { customerMatches } from "../customer-search";

const c = { name: "مطعم السلام", code: "C-7", phone: "+249912345678", whatsapp: "+249999888777", is_active: true, is_cash_customer: false };
describe("the till's customer search", () => {
  it("by the WhatsApp number as by the phone, as stored or as written here; by a part of the name; by the whole code", () => {
    for (const term of ["999888", "0999888777", "+249999888777", "0912345678", "السلام", "C-7", ""]) expect(customerMatches(c, term), term).toBe(true);
    for (const term of ["0111", "C-", "Salam"]) expect(customerMatches(c, term), term).toBe(false);
  });
  it("T009: by the second phone and the English name; a number typed with Arabic digits, spaces, dashes or brackets; letters as the pickers read them", () => {
    const d = { ...c, phone2: "+249155443322", name_en: "Al Salam Restaurant" };
    for (const term of ["0155443322", "٠١٥٥٤٤٣٣٢٢", "0155 443 322", "0155-443-322", "(0155) 443322", "+249 155 443 322", "٠٩٩٩ ٨٨٨ ٧٧٧", "۰۹۱۲۳۴۵۶۷۸", "salam", "Restaurant al", "سلام مطعم", "c-7"]) expect(customerMatches(d, term), term).toBe(true);
    for (const term of ["0155-443-329", "salam 0777", "-", "()", "مطعم النيل"]) expect(customerMatches(d, term), term).toBe(false);
  });
  it("00 for the +, the zero kept after the country's code, and a number pasted with the marks nobody sees", () => {
    for (const term of ["00249912345678", "0024 9912-345-678", "+249 0912 345 678", "249912345678", "\u202a+249 91 234 5678\u202c", "\u2066\u200e0912345678\u2069", "09\u200c123\u200d45678", "\u200fالسلام"]) expect(customerMatches(c, term), JSON.stringify(term)).toBe(true);
    for (const term of ["00249912345679", "0091", "\u200e0913"]) expect(customerMatches(c, term), JSON.stringify(term)).toBe(false);
  });
  it("an older cache without the WhatsApp key is searched by the phone; a stopped one and the cash customer are not shown", () => {
    const old = { ...c, whatsapp: undefined, phone2: undefined, name_en: undefined };
    expect(customerMatches(old, "0912345678")).toBe(true);
    expect(customerMatches(old, "999888")).toBe(false);
    expect(customerMatches({ ...c, is_active: false }, "")).toBe(false);
    expect(customerMatches({ ...c, is_cash_customer: true }, "")).toBe(false);
  });
});
