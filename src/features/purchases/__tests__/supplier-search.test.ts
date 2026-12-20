import { describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));

import { supplierSearchFilter } from "../repository";

// wave-2 fix (M6): a supplier's tax number and registration are stored with ASCII digits (supplier_upsert, the import), so the two are
// searched with the typed digits made ASCII (Arabic-Indic and Persian), the separators kept; the name, code and phone as before.
describe("the suppliers search", () => {
  it("nothing typed: no filter", () => {
    expect(supplierSearchFilter(undefined)).toBeNull();
    expect(supplierSearchFilter("  ")).toBeNull();
  });
  it("a name: as before, and the registration is searched too", () => {
    expect(supplierSearchFilter(" النيل ")).toBe("name.ilike.%النيل%,code.ilike.%النيل%,phone.ilike.%النيل%,tax_number.ilike.%النيل%,commercial_registration.ilike.%النيل%");
  });
  it("«300-777»: the number with its separator", () => {
    expect(supplierSearchFilter("300-777")).toContain(",tax_number.ilike.%300-777%,commercial_registration.ilike.%300-777%");
  });
  it("«۳۰۰-۷۷۷» and «٣٠٠٧٧٧»: the two numbers searched with ASCII digits; the name, code and phone as typed", () => {
    expect(supplierSearchFilter("۳۰۰-۷۷۷")).toBe("name.ilike.%۳۰۰-۷۷۷%,code.ilike.%۳۰۰-۷۷۷%,phone.ilike.%۳۰۰-۷۷۷%,tax_number.ilike.%300-777%,commercial_registration.ilike.%300-777%");
    expect(supplierSearchFilter("٣٠٠٧٧٧")).toContain(",tax_number.ilike.%300777%,commercial_registration.ilike.%300777%");
  });
  it("what would break the filter is dropped: the name, code and phone as before; the two numbers by the customers' rule", () => {
    expect(supplierSearchFilter("a,b(c%d_e")).toBe("name.ilike.%a b c d e%,code.ilike.%a b c d e%,phone.ilike.%a b c d e%,tax_number.ilike.%abcd_e%,commercial_registration.ilike.%abcd_e%");
  });
});

// polish round (S1): the tax number and the registration are searched by the rule the customers search uses (identityTerm): a run of
// blanks or dots becomes '_' (the pattern's one character), the separators kept, the digits ASCII; so «300 777» and «300.777» find a stored
// «300-777» in suppliers as in customers. The name, code and phone stay as typed.
describe("the suppliers search: tax numbers and registrations as the customers search (polish S1)", () => {
  const legal = (t: string) => `,tax_number.ilike.%${t}%,commercial_registration.ilike.%${t}%`;
  const asTyped = (t: string) => `name.ilike.%${t}%,code.ilike.%${t}%,phone.ilike.%${t}%`;
  it("«300 777»: the two numbers as 300_777, the name, code and phone as typed", () => {
    expect(supplierSearchFilter("300 777")).toBe(asTyped("300 777") + legal("300_777"));
  });
  it("«300.777»: the two numbers as 300_777, the name, code and phone as typed", () => {
    expect(supplierSearchFilter("300.777")).toBe(asTyped("300.777") + legal("300_777"));
  });
  it("«۳۰۰-۷۷۷»: the two numbers with ASCII digits and the separator kept", () => {
    expect(supplierSearchFilter("۳۰۰-۷۷۷")).toBe(asTyped("۳۰۰-۷۷۷") + legal("300-777"));
  });
  it("blanks and dots at the ends and in runs: one '_' inside, none at the ends", () => {
    expect(supplierSearchFilter(" 300 . 777. ")).toBe(asTyped("300 . 777.") + legal("300_777"));
  });
  it("the name and the phone filters are unchanged", () => {
    expect(supplierSearchFilter("شركة النيل")).toBe(asTyped("شركة النيل") + legal("شركة_النيل"));
    expect(supplierSearchFilter("0912 345 678")).toBe(asTyped("0912 345 678") + legal("0912_345_678"));
    expect(supplierSearchFilter("+249912345678")).toBe(asTyped("+249912345678") + legal("+249912345678"));
  });
  it("nothing left for the two numbers (only dots): only the name, code and phone", () => {
    expect(supplierSearchFilter("...")).toBe(asTyped("..."));
  });
});

// polish round (N2): a quote, backslash, colon or star is dropped from the term, as the customers search drops it, so none can act as a
// LIKE escape or break the PostgREST filter.
describe("the suppliers search: quotes, backslash, colon and star (polish N2)", () => {
  it("dropped from every clause", () => {
    expect(supplierSearchFilter(`a"b'c\\d:e*f`)).toBe("name.ilike.%abcdef%,code.ilike.%abcdef%,phone.ilike.%abcdef%,tax_number.ilike.%abcdef%,commercial_registration.ilike.%abcdef%");
  });
  it("a trailing backslash cannot escape the closing wildcard", () => {
    expect(supplierSearchFilter("300\\")).toBe("name.ilike.%300%,code.ilike.%300%,phone.ilike.%300%,tax_number.ilike.%300%,commercial_registration.ilike.%300%");
  });
  it("only such characters: no filter", () => {
    expect(supplierSearchFilter(`"'\\:*`)).toBeNull();
  });
});
