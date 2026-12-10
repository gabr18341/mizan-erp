import { describe, expect, it, vi } from "vitest";
import { searchTerms } from "../repository";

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
