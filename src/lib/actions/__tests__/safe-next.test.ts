import { describe, expect, it } from "vitest";
import { safeNext } from "../safe-next";

describe("safeNext", () => {
  it("keeps same-origin paths", () => {
    expect(safeNext("/invite/abc")).toBe("/invite/abc");
  });
  it("falls back for open-redirect shapes", () => {
    for (const bad of ["//evil.com", "https://evil.com", "/\\evil.com", "evil", "", null, undefined]) {
      expect(safeNext(bad)).toBe("/");
    }
  });
});
