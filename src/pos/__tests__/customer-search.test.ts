import { describe, expect, it } from "vitest";
import { customerKeywords } from "@/lib/search/customer-keywords";
import { searchKey } from "../catalog";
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
  it("nothing the till found by a number before the shared rules stops being found: the digits as typed are tried too", () => {
    expect(customerMatches({ ...c, phone: "+204424421004" }, "00-4")).toBe(true);
    // the matcher as it was: the digits typed, without spaces, dashes and brackets, a part of the numbers
    const before = (words: string, term: string) => {
      const number = searchKey(term).replace(/[\s\-\u2010-\u2015().]/g, "");
      return /^\+?\d{3,}$/.test(number) && words.includes(number);
    };
    let seed = 7;
    const rnd = (n: number) => (seed = (seed * 48271) % 2147483647) % n;
    const digits = (n: number) => Array.from({ length: n }, () => "0012449"[rnd(7)]).join("");
    let found = 0;
    for (let i = 0; i < 20000; i++) {
      const d = { ...c, name: "س", phone: `${["+249", "+20", "0", "00249", "2490"][rnd(5)]}${digits(9)}`, whatsapp: undefined };
      const words = searchKey(customerKeywords({ phone: d.phone, phone2: undefined, whatsapp: undefined, nameEn: undefined }));
      // a part of a number of this customer's, or any digits, with separators put between them
      const whole = words.split(" ")[rnd(words.split(" ").length)]!;
      const at = rnd(whole.length - 3);
      const plain = rnd(4) === 0 ? digits(3 + rnd(4)) : whole.slice(at, at + 3 + rnd(10));
      const term = [...plain].map((ch) => ch + ["", "", "", " ", "-", ") "][rnd(6)]).join("");
      if (!before(words, term)) continue;
      found += 1;
      expect(customerMatches(d, term), `${term} in ${words}`).toBe(true);
    }
    expect(found).toBeGreaterThan(5000);
  });
  it("an older cache without the WhatsApp key is searched by the phone; a stopped one and the cash customer are not shown", () => {
    const old = { ...c, whatsapp: undefined, phone2: undefined, name_en: undefined };
    expect(customerMatches(old, "0912345678")).toBe(true);
    expect(customerMatches(old, "999888")).toBe(false);
    expect(customerMatches({ ...c, is_active: false }, "")).toBe(false);
    expect(customerMatches({ ...c, is_cash_customer: true }, "")).toBe(false);
  });
});
