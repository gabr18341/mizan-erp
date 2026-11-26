import { describe, expect, it } from "vitest";
import { safeNext } from "../safe-next";

describe("safeNext", () => {
  it("keeps same-origin paths", () => {
    expect(safeNext("/invite/abc")).toBe("/invite/abc");
  });
  it("keeps query strings of same-origin paths", () => {
    expect(safeNext("/co/settings?tab=1")).toBe("/co/settings?tab=1");
  });
  it("falls back for control characters and whitespace (browsers strip them inside URLs)", () => {
    for (const bad of ["/\t/evil.com", "/\n/evil.com", "/\r/evil.com", "/\0/evil.com", "/ok\u0000", " /ok", "/ok ", "/a b"]) {
      expect(safeNext(bad)).toBe("/");
    }
  });
  it("falls back for slash tricks, encoded or not", () => {
    for (const bad of ["//evil.com", "/\\evil.com", "/%2F/evil.com", "/%5Cevil.com", "/%2fevil.com", "https://evil.com", "javascript:alert(1)"]) {
      expect(safeNext(bad)).toBe("/");
    }
  });
  it("uses the given fallback", () => {
    expect(safeNext("//evil.com", "/home")).toBe("/home");
  });
  it("falls back for open-redirect shapes", () => {
    for (const bad of ["//evil.com", "https://evil.com", "/\\evil.com", "evil", "", null, undefined]) {
      expect(safeNext(bad)).toBe("/");
    }
  });
});
