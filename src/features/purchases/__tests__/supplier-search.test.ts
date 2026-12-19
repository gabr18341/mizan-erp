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
  it("what would break the filter is dropped, as before", () => {
    expect(supplierSearchFilter("a,b(c%d_e")).toBe("name.ilike.%a b c d e%,code.ilike.%a b c d e%,phone.ilike.%a b c d e%,tax_number.ilike.%a b c d e%,commercial_registration.ilike.%a b c d e%");
  });
});
