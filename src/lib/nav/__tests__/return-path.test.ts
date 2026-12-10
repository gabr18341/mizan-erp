import { describe, expect, it } from "vitest";
import { RETURN_PARAM, safeReturnPath, withReturn } from "../return-path";

const C = "11111111-1111-1111-1111-111111111111";

describe("safeReturnPath (the round trip back to where the user was)", () => {
  it("keeps a relative path of the same company, with its query", () => {
    expect(safeReturnPath(`/${C}/sales/invoices/i1`, C)).toBe(`/${C}/sales/invoices/i1`);
    expect(safeReturnPath(`/${C}/sales/new?draft=d1&branch=b1`, C)).toBe(`/${C}/sales/new?draft=d1&branch=b1`);
    expect(safeReturnPath(`/${C}`, C)).toBe(`/${C}`);
    expect(safeReturnPath([`/${C}/sales/debts`, "/x"], C)).toBe(`/${C}/sales/debts`);
  });
  it("refuses another origin, another company and anything that is not a plain path", () => {
    for (const bad of ["https://evil.com", "//evil.com", "/\\evil.com", "/%2f%2fevil.com", "javascript:alert(1)", `/${C}x/sales`,
      "/22222222-2222-2222-2222-222222222222/sales", "/login", " /x", "", `/\t/evil.com`]) {
      expect(safeReturnPath(bad, C)).toBeNull();
    }
    expect(safeReturnPath(undefined, C)).toBeNull();
    expect(safeReturnPath(`/${C}/x`, "")).toBeNull();
  });
});

describe("withReturn", () => {
  it("adds return (encoded) and the extras, keeping the link's own query and fragment", () => {
    const href = withReturn(`/${C}/sales/customers/k1?tab=a#x`, `/${C}/sales/invoices/i1?branch=b`, { focus: "phone" });
    const url = new URL(href, "http://h");
    expect(url.pathname).toBe(`/${C}/sales/customers/k1`);
    expect(url.searchParams.get("tab")).toBe("a");
    expect(url.searchParams.get("focus")).toBe("phone");
    expect(url.searchParams.get(RETURN_PARAM)).toBe(`/${C}/sales/invoices/i1?branch=b`);
    expect(url.hash).toBe("#x");
    // what the target page reads back is accepted
    expect(safeReturnPath(url.searchParams.get(RETURN_PARAM), C)).toBe(`/${C}/sales/invoices/i1?branch=b`);
  });
  it("without a way back, leaves only the extras", () => {
    expect(withReturn("/a", null)).toBe("/a");
    expect(withReturn("/a", undefined, { focus: "phone" })).toBe("/a?focus=phone");
  });
});
