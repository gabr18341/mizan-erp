import { describe, expect, it, vi } from "vitest";
import { customerSearchFilters, identityTerm, searchTerms } from "../repository";

vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));

describe("the customers search (nav round N1)", () => {
  it("finds a phone however it is typed: by its last 9 digits", () => {
    expect(searchTerms("0912 345 678")).toEqual(["912345678"]);
    expect(searchTerms("+249912345678")).toEqual(["912345678"]);
    expect(searchTerms("٠٩١٢٣٤٥٦٧٨")).toEqual(["912345678"]);
  });
  it("keeps words (every one must match) and drops what would break the PostgREST filter", () => {
    expect(searchTerms("محمد  أحمد")).toEqual(["محمد", "أحمد"]);
    expect(searchTerms("a,b(c)*%.:\"'\\")).toEqual(["abc"]);
    expect(searchTerms("   ")).toEqual([]);
    expect(searchTerms("a b c d e")).toHaveLength(3);
  });
});

// wave-2 fix (M5): a tax number or registration is stored as typed with ASCII digits (customer_upsert), separators kept; a search that
// looks like a phone (6..15 digits once the separators are gone) is still looked up by its last 9 digits, AND, on the two numbers, by the
// number as typed (its digits ASCII, its separators kept: «300-777» finds the stored «300-777»).
describe("the customers search: tax numbers and registrations (wave-2 fix)", () => {
  const cols = (t: string) => `name.ilike.*${t}*,code.ilike.*${t}*,phone.ilike.*${t}*,phone2.ilike.*${t}*,whatsapp.ilike.*${t}*,name_en.ilike.*${t}*,tax_number.ilike.*${t}*,commercial_registration.ilike.*${t}*`;
  const legal = (t: string) => `,tax_number.ilike.*${t}*,commercial_registration.ilike.*${t}*`;
  it("T009: every word is looked for in the second phone, the WhatsApp number and the English name too", () => {
    for (const [q, t] of [["0999 888 777", "999888777"], ["Salam", "Salam"]]) for (const col of ["phone2", "whatsapp", "name_en"]) expect(customerSearchFilters(q)[0].split(",")).toContain(`${col}.ilike.*${t}*`);
  });
  it("Persian digits are ASCII too (the server stores ASCII digits)", () => {
    expect(searchTerms("۰۹۱۲۳۴۵۶۷۸")).toEqual(["912345678"]);
    expect(searchTerms("CR ۷۷")).toEqual(["CR", "77"]);
  });
  it("«300-777»: the phone clause and the number with its separator", () => {
    expect(customerSearchFilters("300-777")).toEqual([cols("300777") + legal("300-777")]);
  });
  it("«۳۰۰-۷۷۷» (Persian digits): the same", () => {
    expect(customerSearchFilters("۳۰۰-۷۷۷")).toEqual([cols("300777") + legal("300-777")]);
  });
  it("«٣٠٠٧٧٧» (Arabic-Indic digits, no separator): the number itself, nothing added", () => {
    expect(customerSearchFilters("٣٠٠٧٧٧")).toEqual([cols("300777")]);
  });
  it("a blank or a dot (unsafe in the filter) stands for one character; the filter stays safe", () => {
    expect(customerSearchFilters(" 300 777 ")).toEqual([cols("300777") + legal("300_777")]);
    expect(customerSearchFilters("CR.77")).toEqual([cols("CR77") + legal("CR_77")]);
    expect(identityTerm('٣٠٠,(7)"7\'\\*%:7')).toBe("300777");
  });
  it("a name or several words: as before (every word must match, nothing added)", () => {
    expect(customerSearchFilters("محمد أحمد")).toEqual([cols("محمد"), cols("أحمد")]);
    expect(customerSearchFilters("CR-12/2020")).toEqual([cols("CR-12/2020")]);
    expect(customerSearchFilters("   ")).toEqual([]);
    for (const q of ["00249912345678", "\u202a+249 91 234 5678\u202c", "0912-345-678"]) expect(searchTerms(q)).toEqual(["912345678"]);
  });
});
