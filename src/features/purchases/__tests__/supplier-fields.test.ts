import { describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));
import { supplierCredit } from "../supplier-credit";
import { supplierFilterQuery, supplierFilters } from "../supplier-filter";
import { purchasesRepo } from "../repository";
import { purchasesService, supplierPayload } from "../service";

// T009: the kind, country, category and credit limit of a supplier.
const CAT = "99999999-0000-4000-8000-000000000002";

describe("the credit a supplier gives", () => {
  it("used = what we owe, left = the rest; at the limit it is not passed, one piastre more it is", () => {
    expect(supplierCredit("1000", 400.5)).toEqual({ limit: "1000.00", used: "400.50", left: "599.50", over: false });
    expect(supplierCredit("1000", "400", BigInt(60000))).toEqual({ limit: "1000.00", used: "1000.00", left: "0.00", over: false });
    expect(supplierCredit("1000", "400", BigInt(60001))).toEqual({ limit: "1000.00", used: "1000.01", left: "0.00", over: true });
  });
  it("our advances use nothing, and are taken off a new purchase; no limit = nothing to say; a limit of zero is a limit", () => {
    expect(supplierCredit("1000", -200)).toMatchObject({ used: "0.00", left: "1000.00", over: false });
    expect(supplierCredit("1000", -200, BigInt(110000))).toMatchObject({ used: "900.00", over: false });
    expect(supplierCredit(null, 5)).toBeNull();
    expect(supplierCredit(undefined, 5)).toBeNull();
    expect(supplierCredit("0", 0, BigInt(1))).toMatchObject({ over: true });
  });
});

describe("the filters in the address", () => {
  const of = (q: Record<string, string>) => supplierFilters((k) => q[k]);
  it("a kind, a country code and a category; anything else is no filter; the address reads back", () => {
    expect(of({ kind: "imported", country: "CN", category: CAT })).toEqual({ kind: "imported", country: "CN", categoryId: CAT });
    expect(of({ kind: "other", country: "china", category: "x&y=1" })).toEqual({ kind: "", country: "", categoryId: "" });
    expect(supplierFilterQuery(of({ kind: "local", category: CAT }))).toBe(`&kind=local&category=${CAT}`);
    expect(supplierFilterQuery(of({}))).toBe("");
  });
});

describe("what is sent", () => {
  it("each field under its own key; an emptied one as null", () => {
    expect(supplierPayload({ name: "م", supplierKind: "imported", country: "CN", categoryId: CAT, creditLimit: "2500.5" } as never)).toMatchObject({ supplier_kind: "imported", country: "CN", category_id: CAT, credit_limit: 2500.5 });
    expect(supplierPayload({ name: "م", supplierKind: null, country: null, categoryId: null, creditLimit: null } as never)).toMatchObject({ supplier_kind: null, country: null, category_id: null, credit_limit: null });
    const none = supplierPayload({ name: "م" } as never) as object;
    for (const k of ["supplier_kind", "country", "category_id", "credit_limit"]) expect(none).not.toHaveProperty(k);
  });
  it("the aging and the summary take the filters under the RPC's names, and none that is not set", async () => {
    const aging = vi.spyOn(purchasesRepo, "apAging").mockResolvedValue({ ok: true, data: { rows: [] } } as never);
    const summary = vi.spyOn(purchasesRepo, "summary").mockResolvedValue({ ok: true, data: {} } as never);
    await purchasesService.apAging("c", { kind: "imported", country: "CN", categoryId: CAT });
    expect(aging).toHaveBeenLastCalledWith("c", { supplier_kind: "imported", country: "CN", category_id: CAT });
    await purchasesService.apAging("c", { kind: "", country: "", categoryId: "" });
    expect(aging).toHaveBeenLastCalledWith("c", {});
    await purchasesService.summary("c", { groupBy: "supplier", kind: "local", country: "", categoryId: "" });
    expect(summary).toHaveBeenLastCalledWith("c", { group_by: "supplier", supplier_kind: "local" });
  });
});
